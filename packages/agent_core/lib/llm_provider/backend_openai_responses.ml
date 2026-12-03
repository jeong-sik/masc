(** OpenAI Responses API codec.

    Responses is item-based: assistant messages, reasoning summaries, function
    calls, and function-call outputs are all ordered items. Keep this separate
    from the Chat Completions codec so [choices[].message] assumptions cannot
    leak into Responses request/response handling. *)

open Types

type request_artifact = Yojson.Safe.t Request_artifact_internal.t

let request_json = Request_artifact_internal.payload
let request_payload artifact = Yojson.Safe.to_string (request_json artifact)
let request_output_token_receipt = Request_artifact_internal.output_token_receipt
open Result.Syntax

let opt_bind opt f =
  match opt with
  | Some value -> f value
  | None -> None
;;

let json_string_opt = function
  | `String s -> Some s
  | `Assoc _ | `List _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null -> None
;;

let json_int_opt = function
  | `Int n -> Some n
  | `Intlit s -> int_of_string_opt s
  | `Float _ | `String _ | `Assoc _ | `List _ | `Bool _ | `Null -> None
;;

let assoc_remove keys fields =
  List.filter (fun (key, _) -> not (List.mem key keys)) fields
;;

let response_phase_metadata_key = "openai.responses.phase"

type response_phase =
  | Commentary
  | Final_answer

let response_phase_to_wire = function
  | Commentary -> "commentary"
  | Final_answer -> "final_answer"
;;

let response_phase_metadata phase =
  response_phase_metadata_key, `String (response_phase_to_wire phase)
;;

let response_phase_of_metadata metadata =
  match List.assoc_opt response_phase_metadata_key metadata with
  | None -> None
  | Some (`String "commentary") -> Some Commentary
  | Some (`String "final_answer") -> Some Final_answer
  | Some (`String raw) ->
    invalid_arg
      (Printf.sprintf
         "Backend_openai_responses.phase: unsupported %s=%S"
         response_phase_metadata_key
         raw)
  | Some (`Assoc _ | `List _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null) ->
    invalid_arg
      (Printf.sprintf
         "Backend_openai_responses.phase: %s must be a string"
         response_phase_metadata_key)
;;

let responses_raw_reasoning_item_of_redacted data =
  try
    match Json_util.from_string_bounded_exn data with
    | `Assoc fields as json ->
      (match List.assoc_opt "type" fields with
       | Some (`String "reasoning") -> Some json
       | Some (`Assoc _ | `List _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null)
       | Some (`String _)
       | None -> None)
    | `List _ | `String _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null -> None
  with
  | Yojson.Json_error _ -> None
;;

let message_has_responses_raw_reasoning (msg : message) =
  List.exists
    (function
      | RedactedThinking data ->
        Option.is_some (responses_raw_reasoning_item_of_redacted data)
      | Text _
      | Thinking _
      | ReasoningDetails _
      | ToolUse _
      | ToolReference _
      | ToolResult _
      | Image _
      | Document _
      | Audio _ -> false)
    msg.content
;;

let validate_projected_opaque_reasoning (messages : message list) =
  List.iteri
    (fun message_index (message : message) ->
       List.iteri
         (fun block_index -> function
            | RedactedThinking data
              when Option.is_none (responses_raw_reasoning_item_of_redacted data) ->
              invalid_arg
                (Printf.sprintf
                   "Backend_openai_responses.build_request: malformed opaque reasoning \
                    at history index %d block %d"
                   message_index
                   block_index)
            | RedactedThinking _
            | Text _
            | Thinking _
            | ReasoningDetails _
            | ToolUse _
            | ToolReference _
            | ToolResult _
            | Image _
            | Document _
            | Audio _ -> ())
         message.content)
    messages
;;

(* Unlike Chat Completions, the OpenAI Responses API defaults function tool
   [strict] to [true] when omitted. Non-strict tools (including schemas with
   optional fields, mutually exclusive alternatives, or keywords such as
   [uniqueItems]) must explicitly send ["strict": false] unless the caller
   opted into strict mode. *)
let responses_tool_json tool =
  let definition = Backend_openai_serialize.tool_definition_of_json tool in
  let definition =
    match definition.strict with
    | Some _ -> definition
    | None -> { definition with strict = Some false }
  in
  `Assoc
    (("type", `String "function")
     :: Backend_openai_serialize.tool_definition_fields definition)
;;

let rec content_has_tool_reference blocks =
  List.exists
    (function
      | ToolReference _ -> true
      | ToolResult { content_blocks = Some nested; _ } -> content_has_tool_reference nested
      | Text _
      | Thinking _
      | ReasoningDetails _
      | RedactedThinking _
      | ToolUse _
      | ToolResult { content_blocks = None; _ }
      | Image _
      | Document _
      | Audio _ -> false)
    blocks
;;

let content_string_of_tool_result ~content ~content_blocks =
  match content_blocks with
  | Some blocks when content_has_tool_reference blocks ->
    Utf8_sanitize.sanitize content
  | Some blocks ->
    Yojson.Safe.to_string (`List (List.map Api_common.content_block_to_json blocks))
  | None -> Utf8_sanitize.sanitize content
;;

let input_text_content_part text =
  `Assoc [ "type", `String "input_text"; "text", `String (Utf8_sanitize.sanitize text) ]
;;

let input_image_content_part ~media_type ~source =
  (* The responses surface takes image_url OR file_id on input_image,
     mutually exclusive; the docs' file_id names a Files API upload. Same
     three-carrier mapping as the chat serializer. *)
  match source with
  | Url url ->
    `Assoc [ "type", `String "input_image"; "image_url", `String url ]
  | File_id file_id ->
    `Assoc [ "type", `String "input_image"; "file_id", `String file_id ]
  | Base64 _ ->
    let image_url =
      Api_common.base64_media_data_url
        ~backend:"openai_responses"
        ~block:"image"
        ~media_type
        source
    in
    `Assoc [ "type", `String "input_image"; "image_url", `String image_url ]
;;

let input_content_part_of_block = function
  | Text s -> Some (input_text_content_part s)
  | Image { media_type; source } ->
    Some (input_image_content_part ~media_type ~source)
  | Document { media_type; source } ->
    (match source with
     | File_id file_id ->
       Some (`Assoc [ "type", `String "input_file"; "file_id", `String file_id ])
     | Url url ->
       Some (`Assoc [ "type", `String "input_file"; "file_url", `String url ])
     | Base64 _ ->
       let file_data =
         Api_common.base64_media_data_url
           ~backend:"openai_responses"
           ~block:"document"
           ~media_type
           source
       in
       let file = [ "type", `String "input_file"; "file_data", `String file_data ] in
       (* Responses requires a filename for inline PDF data. *)
       let file =
         if String.equal (String.lowercase_ascii media_type) "application/pdf"
         then file @ [ "filename", `String "document.pdf" ]
         else file
       in
       Some (`Assoc file))
  | Audio { media_type; source } ->
    let format =
      Backend_openai_serialize.openai_audio_format_wire
        ~backend:"openai_responses"
        media_type
    in
    let data =
      Api_common.base64_media_payload
        ~backend:"openai_responses"
        ~block:"audio"
        source
    in
    Some
      (`Assoc
          [ "type", `String "input_audio"
          ; "input_audio", `Assoc [ "data", `String data; "format", `String format ]
          ])
  | Thinking _ | ReasoningDetails _ | RedactedThinking _ | ToolUse _ | ToolReference _ | ToolResult _ ->
    None
;;

let output_text_content_part text =
  `Assoc [ "type", `String "output_text"; "text", `String (Utf8_sanitize.sanitize text) ]
;;

let with_response_phase phase fields =
  match phase with
  | Some phase -> ("phase", `String (response_phase_to_wire phase)) :: fields
  | None -> fields
;;

let message_item ~role content_blocks =
  match List.filter_map input_content_part_of_block content_blocks with
  | [] ->
    let text = Api_common.text_blocks_to_string content_blocks in
    if Api_common.string_is_blank text
    then []
    else
      [ `Assoc [ "role", `String role; "content", `String (Utf8_sanitize.sanitize text) ]
      ]
  | parts -> [ `Assoc [ "role", `String role; "content", `List parts ] ]
;;

let assistant_output_item_of_block ?phase = function
  | Thinking { content; _ } when not (Api_common.string_is_blank content) ->
    Some
      (`Assoc
          [ "type", `String "reasoning"
          ; ( "summary"
            , `List [ `Assoc [ "type", `String "summary_text"; "text", `String content ] ]
            )
          ])
  | ReasoningDetails _ -> None
  | Text s when not (Api_common.string_is_blank s) ->
    Some
      (`Assoc
          (with_response_phase
             phase
             [ "type", `String "message"
             ; "role", `String "assistant"
             ; "content", `List [ output_text_content_part s ]
             ]))
  | RedactedThinking data -> responses_raw_reasoning_item_of_redacted data
  | ToolUse { id; name; input } ->
    Some
      (`Assoc
          [ "type", `String "function_call"
          ; "call_id", `String (Tool_call_id_wire.wire_id_for_openai id)
          ; "name", `String name
          ; "arguments", `String (Yojson.Safe.to_string input)
          ])
  | Thinking _ | Text _ | ToolResult _ | ToolReference _ | Image _ | Document _ | Audio _ -> None
;;

(* Responses function outputs accept an array of input_text/input_image/input_file,
   not the full input-message union (in particular, not input_audio). Project
   images natively and retain other structured blocks as their existing JSON
   text representation. Nested image-bearing results use text boundaries because
   the output union has no native nested tool_result part. Their identity and
   error flag enclose the ordered child parts. The canonical checkpoint stays
   unchanged.
   https://github.com/openai/openai-python/blob/main/src/openai/types/responses/response_function_call_output_item_list_param.py *)
let rec tool_output_parts = function
  | Text text -> [ input_text_content_part text ]
  | Image { media_type; source } ->
    [ input_image_content_part ~media_type ~source ]
  | ToolResult { tool_use_id; outcome; content_blocks = Some blocks; _ }
    when content_has_image blocks ->
    let identity =
      Yojson.Safe.to_string
        (`Assoc
            [ "tool_use_id", `String (Tool_call_id_wire.wire_id_for_openai tool_use_id)
            ; "is_error", `Bool (tool_result_outcome_is_error outcome)
            ])
    in
    input_text_content_part ("Begin nested tool result " ^ identity)
    :: (List.concat_map tool_output_parts blocks
        @ [ input_text_content_part ("End nested tool result " ^ identity) ])
  | (Thinking _ | ReasoningDetails _ | RedactedThinking _ | ToolUse _
    | ToolReference _ | ToolResult _ | Document _ | Audio _) as block ->
    [ input_text_content_part
        (Yojson.Safe.to_string (Api_common.content_block_to_json block)) ]
;;

let function_call_output_content ~content ~content_blocks =
  match content_blocks with
  | Some blocks when not (content_has_tool_reference blocks) && content_has_image blocks ->
    `List (List.concat_map tool_output_parts blocks)
  | Some _ | None -> `String (content_string_of_tool_result ~content ~content_blocks)
;;

let function_call_output_item ~tool_use_id ~content ~content_blocks =
  `Assoc
    [ "type", `String "function_call_output"
    ; "call_id", `String (Tool_call_id_wire.wire_id_for_openai tool_use_id)
    ; "output", function_call_output_content ~content ~content_blocks
    ]
;;

let tool_result_items blocks =
  blocks
  |> List.filter_map (function
    | ToolResult { tool_use_id; content; content_blocks; _ } ->
      Some (function_call_output_item ~tool_use_id ~content ~content_blocks)
    | Text _
    | Thinking _
    | ReasoningDetails _
    | RedactedThinking _
    | ToolUse _
    | ToolReference _
    | Image _
    | Document _
    | Audio _ -> None)
;;

(* The API takes a reasoning item back only together with the item it came
   before, and refuses one with nothing after it. Admission can remove that
   item: a refused call leaves its group empty and [Response_replay.retain]
   drops the group, and a length-cut response loses its cut call the same way.
   History keeps the reasoning; only this request leaves it out. *)
let without_trailing_reasoning groups =
  let rec drop = function
    | (Response_replay.Reasoning, _) :: rest -> drop rest
    | ((Response_replay.Message _ | Response_replay.Function_call | Response_replay.Image_generation), _) :: _ as kept ->
      kept
    | [] -> []
  in
  List.rev (drop (List.rev groups))
;;

let input_items_of_native_groups content replay =
  let groups =
    match Response_replay.partition ~content replay with
    | Ok groups -> without_trailing_reasoning groups
    | Error detail -> invalid_arg detail
  in
  List.concat_map
    (fun (kind, blocks) ->
       match kind with
       | Response_replay.Message phase ->
         let parts = List.map (function
           | Text text -> output_text_content_part text
           | Thinking _ | ReasoningDetails _ | RedactedThinking _ | ToolUse _
           | ToolResult _ | ToolReference _ | Image _ | Document _ | Audio _ ->
             invalid_arg "responses_replay:message_content_kind") blocks in
         [`Assoc (Response_replay.phase_fields phase @
           ["type", `String "message"; "role", `String "assistant"; "content", `List parts])]
       | Response_replay.Reasoning | Response_replay.Function_call | Response_replay.Image_generation ->
         List.filter_map assistant_output_item_of_block blocks)
    groups
;;

let input_items_of_message (msg : message) =
  match msg.role with
  | System -> message_item ~role:"system" msg.content
  | User ->
    let tool_results = tool_result_items msg.content in
    let non_tool_content =
      List.filter
        (function
          | ToolResult _ | ToolReference _ -> false
          | Text _
          | Thinking _
          | ReasoningDetails _
          | RedactedThinking _
          | ToolUse _
          | Image _
          | Document _
          | Audio _ -> true)
        msg.content
    in
    tool_results @ message_item ~role:"user" non_tool_content
  | Assistant ->
    (match Response_replay.of_metadata ~content:msg.content msg.metadata with
     | Error detail -> invalid_arg detail
     | Ok (Some replay) ->
       if List.mem_assoc response_phase_metadata_key msg.metadata then
         invalid_arg "responses_replay:aggregate_phase_conflict";
       input_items_of_native_groups msg.content replay
     | Ok None ->
       let phase = response_phase_of_metadata msg.metadata in
       List.filter_map (assistant_output_item_of_block ?phase) msg.content)
  | Tool -> tool_result_items msg.content
;;

let tool_choice_to_responses_json = function
  | Auto -> Some (`String "auto")
  | Any -> Some (`String "required")
  | None_ -> Some (`String "none")
  | Tool name -> Some (`Assoc [ "type", `String "function"; "name", `String name ])
;;

let responses_json_schema_payload schema =
  match Backend_openai_request.openai_json_schema_payload schema with
  | `Assoc fields ->
    let schema_fields =
      assoc_remove [ "description" ] fields
      @
      match List.assoc_opt "description" fields with
      | Some (`String _ as description) -> [ "description", description ]
      | Some (`Assoc _ | `List _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null) | None
        -> []
    in
    `Assoc (("type", `String "json_schema") :: schema_fields)
  | `List _ | `String _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null ->
    `Assoc
      [ "type", `String "json_schema"
      ; "name", `String (Provider_config.structured_output_name_of_schema
                            (Types.json_schema_domain schema))
      ; "schema", Types.json_schema_domain schema
      ; "strict", `Bool true
      ]
;;

let response_text_config_of_config (config : Provider_config.t) =
  match Backend_openai_request.structured_schema_of_config config with
  | Some schema -> Some (`Assoc [ "format", responses_json_schema_payload schema ])
  | None when config.response_format = JsonMode ->
    Some (`Assoc [ "format", `Assoc [ "type", `String "json_object" ] ])
  | None -> None
;;

(* OpenAI Responses explicit prompt-cache breakpoint marker (GPT-5.6 / 6 / 6.2).
   Always emit ["mode": "explicit"] (never empty [{}]) and omit ["ttl"] so the
   breakpoint inherits the default 30m lifetime rather than triggering 2.5x 12h
   cache writes. *)
let explicit_cache_breakpoint = `Assoc [ "mode", `String "explicit" ]

let is_breakpoint_eligible_content_type = function
  | "input_text" | "input_image" | "input_file" -> true
  | _ -> false
;;

let attach_breakpoint_to_part = function
  | `Assoc fields ->
    (match List.assoc_opt "type" fields with
     | Some (`String part_type) when is_breakpoint_eligible_content_type part_type ->
       Some
         (`Assoc
            (assoc_remove [ "prompt_cache_breakpoint" ] fields
             @ [ "prompt_cache_breakpoint", explicit_cache_breakpoint ]))
     | Some _ | None -> None)
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> None
;;

let attach_breakpoint_to_last_eligible_part (parts : Yojson.Safe.t list) =
  let rec loop acc = function
    | [] -> None
    | part :: rest ->
      (match attach_breakpoint_to_part part with
       | Some marked -> Some (List.rev rest @ (marked :: acc))
       | None -> loop (part :: acc) rest)
  in
  loop [] (List.rev parts)
;;

let attach_breakpoint_to_field ~field fields =
  match List.assoc_opt field fields with
  | Some (`String s) ->
    let marked_list =
      `List
        [ `Assoc
            [ "type", `String "input_text"
            ; "text", `String s
            ; "prompt_cache_breakpoint", explicit_cache_breakpoint
            ]
        ]
    in
    let updated =
      List.map (fun (k, v) -> if String.equal k field then k, marked_list else k, v) fields
    in
    Some (`Assoc updated)
  | Some (`List parts) ->
    Option.map
      (fun marked_parts ->
         let updated =
           List.map
             (fun (k, v) -> if String.equal k field then k, `List marked_parts else k, v)
             fields
         in
         `Assoc updated)
      (attach_breakpoint_to_last_eligible_part parts)
  | Some (`Assoc _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null) | None -> None
;;

(* Attach a breakpoint ONLY to schema-eligible Responses input items:
   - [EasyInputMessage] with role [developer | system | user] (array parts of
     [input_text | input_image | input_file], converting plain-string [content])
   - [FunctionCallOutput] ([type = "function_call_output"], array parts of
     [input_text | input_image | input_file], converting plain-string [output])
   Never mark [assistant] [ResponseOutputMessage]/[output_text], [function_call],
   [reasoning], or [input_audio] (OpenAI rejects [prompt_cache_breakpoint] on
   [ResponseOutputText] with HTTP 400). *)
let attach_breakpoint_to_item = function
  | `Assoc fields ->
    (match List.assoc_opt "type" fields, List.assoc_opt "role" fields with
     | Some (`String "function_call_output"), _ ->
       attach_breakpoint_to_field ~field:"output" fields
     | (None | Some (`String "message")), Some (`String ("developer" | "system" | "user")) ->
       attach_breakpoint_to_field ~field:"content" fields
     | _, _ -> None)
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> None
;;

let attach_breakpoint_to_last_eligible_item (items : Yojson.Safe.t list) =
  let rec loop acc = function
    | [] -> None
    | item :: rest ->
      (match attach_breakpoint_to_item item with
       | Some marked -> Some (List.rev rest @ (marked :: acc))
       | None -> loop (item :: acc) rest)
  in
  loop [] (List.rev items)
;;

(* Split [messages] into [(prefix, trailing_volatile)] ONLY when [messages]
   ends with a non-empty contiguous suffix of trailing volatile context
   messages ([System_context] | [Outside_context]) AND zero such messages
   appear earlier in [prefix]. *)
let split_trailing_system_context (messages : message list) =
  let is_trailing_volatile (m : message) =
    match m.origin with
    | System_context | Outside_context -> true
    | Conversation
    | Historical_system_context
    | Recovery_instruction
    | Tool_result_followup
    | Agent_instruction -> false
  in
  let rec take_rev suffix = function
    | m :: rest when is_trailing_volatile m -> take_rev (m :: suffix) rest
    | rest -> List.rev rest, suffix
  in
  let prefix, trailing = take_rev [] (List.rev messages) in
  match trailing with
  | [] -> None
  | _ :: _ ->
    if List.exists is_trailing_volatile prefix then None else Some (prefix, trailing)
;;

(* Output-token budget (clamp WARN included) and sampling-drop policy
   (dialect WARN included) are single-sourced with the Chat Completions
   builder; Responses only renames the budget wire field to
   [max_output_tokens]. *)
let add_sampling_field = Backend_openai_request.add_sampling_field

(* The reasoning blocks this codec puts on the wire, and the ones it
   drops. Separated from [build_request] so a caller that must size a
   request before building it gets the same answer the wire will give;
   the diagnostic [observe] stays at the call site, which keeps this a
   function of its arguments. *)
let project_history ?(tools_present = false) config messages =
  let caps = Input_budget.capabilities_of_config config in
  let messages, _documents_degraded =
    Api_common.degrade_document_messages
      ~wire_form:Api_common.Document_input_file_part
      ~supports_document_input:caps.supports_document_input
      messages
  in
  let messages, _images_degraded =
    Api_common.degrade_image_messages
      ~supports_image_input:caps.supports_image_input
      messages
  in
  Reasoning_history_projection.project_for_provider_config
    ~tools_present
    ~assistant_has_payload:(fun content -> content <> [])
    ~reasoning_block_supported:(function
      | RedactedThinking _ | Thinking _ -> true
      | ReasoningDetails _
      | Text _
      | ToolUse _
      | ToolReference _
      | ToolResult _
      | Image _
      | Document _
      | Audio _ -> false)
    config
    messages
;;

let build_request_artifact
      ?(stream = false)
      ~(config : Provider_config.t)
      ~(messages : message list)
      ?(tools : Yojson.Safe.t list = [])
      ()
  =
  let tools = Backend_openai_request.effective_tools config tools in
  let caps = Input_budget.capabilities_of_config config in
  let projected_messages =
    match project_history ~tools_present:(tools <> []) config messages with
    | Error error ->
      invalid_arg
        ("Backend_openai_responses.build_request: "
         ^ Reasoning_history_projection.error_to_string error)
    | Ok projection ->
      Reasoning_history_projection.observe ~component:"backend_openai_responses" ~stream projection;
      validate_projected_opaque_reasoning projection.messages;
      projection.messages
  in
  let dialect = Reasoning_dialect.for_provider_config config in
  let output_token_receipt =
    Backend_openai_request.output_token_receipt
      ~envelope:
        (Provider_http_codec.output_token_envelope Provider_http_codec.openai_responses)
      config
  in
  let request_control =
    (match Provider_config.validate_reasoning_effort_request config with
     | Ok () -> ()
     | Error reason ->
       invalid_arg (Printf.sprintf "Backend_openai_responses.reasoning_effort: %s" reason));
    match
      Reasoning_dialect.request_control_fields
        Reasoning_dialect.Responses
        dialect
        ~enable_thinking:config.enable_thinking
        ~preserve_thinking:config.preserve_thinking
        ~reasoning_effort:config.reasoning_effort
        ()
    with
    | Ok artifact -> artifact
    | Error rejection ->
      invalid_arg (Reasoning_dialect.request_control_rejection_to_message rejection)
  in
  let has_previous_response_id =
    match config.previous_response_id with
    | Some id when not (Api_common.string_is_blank id) -> true
    | Some _ | None -> false
  in
  let use_developer_system_carrier =
    match caps.Capabilities.responses_system_prompt_carrier with
    | Capabilities.Responses_developer_message -> not has_previous_response_id
    | Capabilities.Responses_instructions -> false
  in
  let developer_system_items =
    match use_developer_system_carrier, config.system_prompt with
    | true, Some s when not (Api_common.string_is_blank s) ->
      message_item ~role:"developer" [ Text s ]
    | true, (Some _ | None) | false, (Some _ | None) -> []
  in
  let input_items, explicit_pre_ext_breakpoint_attached =
    if
      caps.Capabilities.supports_explicit_cache_opt_out
      && config.cache_system_prompt
      && not has_previous_response_id
    then (
      match split_trailing_system_context projected_messages with
      | None ->
        developer_system_items @ List.concat_map input_items_of_message projected_messages, false
      | Some (prefix_messages, trailing_system_context) ->
        let prefix_items =
          developer_system_items @ List.concat_map input_items_of_message prefix_messages
        in
        let suffix_items = List.concat_map input_items_of_message trailing_system_context in
        (match suffix_items with
         | [] -> prefix_items, false
         | _ :: _ ->
           (match attach_breakpoint_to_last_eligible_item prefix_items with
            | Some marked_prefix -> marked_prefix @ suffix_items, true
            | None -> prefix_items @ suffix_items, false)))
    else
      developer_system_items @ List.concat_map input_items_of_message projected_messages, false
  in
  let body =
    [ "model", `String config.model_id
    ; "input", `List input_items
    ]
  in
  let body =
    match Types.output_token_receipt_effective output_token_receipt with
    | Some mt -> body @ [ "max_output_tokens", `Int mt ]
    | None -> body
  in
  let body =
    match config.previous_response_id with
    | Some id when not (Api_common.string_is_blank id) ->
      ("previous_response_id", `String id) :: body
    | Some _ | None -> body
  in
  let body =
    match use_developer_system_carrier, config.system_prompt with
    | false, Some s when not (Api_common.string_is_blank s) ->
      ("instructions", `String (Utf8_sanitize.sanitize s)) :: body
    | true, (Some _ | None) | false, (Some _ | None) -> body
  in
  let body =
    let emit_explicit_cache_mode =
      (caps.Capabilities.supports_explicit_cache_opt_out && not config.cache_system_prompt)
      || explicit_pre_ext_breakpoint_attached
    in
    if emit_explicit_cache_mode
    then ("prompt_cache_options", `Assoc [ "mode", `String "explicit" ]) :: body
    else body
  in
  let body =
    match config.temperature with
    | Some t -> add_sampling_field dialect config Capabilities.Temperature (`Float t) body
    | None -> body
  in
  let body =
    match config.top_p with
    | Some p -> add_sampling_field dialect config Capabilities.Top_p (`Float p) body
    | None -> body
  in
  let body =
    match response_text_config_of_config config with
    | Some text -> ("text", text) :: body
    | None -> body
  in
  let body = request_control.fields @ body in
  let body =
    if
      request_control.fields <> []
      || List.exists message_has_responses_raw_reasoning projected_messages
    then ("include", `List [ `String "reasoning.encrypted_content" ]) :: body
    else body
  in
  let body =
    (* Same emission gate as the Chat builder
       ([Backend_openai_request.should_emit_tool_choice]): advisory [Auto]
       is suppressed when the model does not support tool_choice. Only the
       wire mapping ([tool_choice_to_responses_json]) is Responses-specific. *)
    if Backend_openai_request.should_emit_tool_choice config
    then (
      match config.tool_choice, Backend_openai_request.effective_tool_choice config with
      | Some choice, Some _ ->
        (match tool_choice_to_responses_json choice with
         | Some choice -> ("tool_choice", choice) :: body
         | None -> body)
      | Some _, None | None, _ -> body)
    else body
  in
  let image_gen_tools =
    match config.output_media, caps.Capabilities.image_output with
    | Some opts, Capabilities.In_turn_openai_responses_tool ->
      List.iter
        (fun field ->
           Backend_openai_request.warn_capability_drop
             ~model_id:config.model_id
             ~field:("output_media." ^ field))
        (Provider_config.unsupported_image_generation_options
           ~contract:Capabilities.In_turn_openai_responses_tool
           opts);
      let fields = [ "type", `String "image_generation" ] in
      let fields =
        match opts.size with
        | Some sz when not (Api_common.string_is_blank sz) ->
          fields @ [ "size", `String (String.trim sz) ]
        | Some _ | None -> fields
      in
      let fields =
        match opts.quality with
        | Some q when not (Api_common.string_is_blank q) ->
          fields @ [ "quality", `String (String.trim q) ]
        | Some _ | None -> fields
      in
      [ `Assoc fields ]
    | ( Some _
      , ( Capabilities.No_image_output
        | Capabilities.In_turn_gemini_modalities
        | Capabilities.In_turn_openai_chat_modalities
        | Capabilities.In_turn_codex_item
        | Capabilities.In_turn_acp_chunk
        | Capabilities.Endpoint_images_api _ ) )
    | None, _ -> []
  in
  let body =
    match List.map responses_tool_json tools @ image_gen_tools with
    | [] -> body
    | ts -> ("tools", `List ts) :: body
  in
  let body =
    let tools_present = tools <> [] in
    let disable_parallel =
      Capabilities.effective_disable_parallel_tool_use
        ~caller_disabled:config.disable_parallel_tool_use
        ~supports_parallel_tool_calls:caps.supports_parallel_tool_calls
        ~tools_present
    in
    Backend_openai_serialize.parallel_tool_calls_fields ~disable_parallel ~tools_present
    @ body
  in
  let body = if stream then ("stream", `Bool true) :: body else body in
  let body =
    match
      Provider_config.cache_session_wire config,
      Provider_config.validated_cache_session_key config
    with
    | Capabilities.No_cache_session_wire, (Some _ | None)
    | Capabilities.Openrouter_session_id, (Some _ | None)
    | Capabilities.Prompt_cache_key, None -> body
    | Capabilities.Prompt_cache_key, Some key -> ("prompt_cache_key", `String key) :: body
  in
  let body =
    match config.prompt_cache_retention with
    | Some retention ->
      if caps.Capabilities.supports_explicit_cache_opt_out
      then
        invalid_arg
          (Printf.sprintf
             "Backend_openai_responses.build_request: model %S uses prompt_cache_options \
              and does not accept legacy prompt_cache_retention = %S"
             config.model_id
             (Provider_config.prompt_cache_retention_to_string retention));
      ( "prompt_cache_retention"
      , `String (Provider_config.prompt_cache_retention_to_string retention) )
      :: body
    | None -> body
  in
  let body =
    match config.store with
    | Some store -> ("store", `Bool store) :: body
    | None -> body
  in
  let body =
    match config.truncation with
    | Some truncation ->
      ("truncation", `String (Provider_config.responses_truncation_to_string truncation))
      :: body
    | None -> body
  in
  Request_artifact_internal.create
    ~payload:(`Assoc body)
    ~output_token_receipt
;;

let build_request ?stream ~config ~messages ?tools () =
  build_request_artifact ?stream ~config ~messages ?tools () |> request_payload
;;

let output_text_of_content = function
  | `Assoc fields ->
    (match List.assoc_opt "type" fields, List.assoc_opt "text" fields with
     | Some (`String ("output_text" | "text")), Some (`String text) -> Some text
     | _, _ -> None)
  | `List _ | `String _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null -> None
;;

let content_blocks_of_output_message item =
  match Json_util.assoc_member_opt "content" item with
  | Some (`List content) ->
    content |> List.filter_map output_text_of_content |> List.map (fun text -> Text text)
  | Some (`String text) when not (Api_common.string_is_blank text) -> [ Text text ]
  | Some (`String _)
  | Some (`Assoc _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null)
  | None -> []
;;

let content_blocks_of_reasoning_item item =
  Result.map (function
    | Responses_reasoning.Plaintext channels ->
      (match Responses_reasoning.selected channels with
       | None -> [] | Some(_,content) -> [ Thinking {signature=None;content} ])
    | Opaque item -> [ RedactedThinking (Yojson.Safe.to_string item) ])
    (Responses_reasoning.decode item)
;;

(* What one output item becomes. A [function_call] whose argument text is not
   one JSON object is a call the model made that cannot run: it leaves
   [content] for [unreadable_tool_uses], and its replay group then holds no
   block, the way a dropped call's group does. *)
type output_item_projection =
  | Output_blocks of content_block list
  | Unreadable_function_call of
      { tool_use_id : string
      ; tool_name : string
      ; arguments : string
      ; arguments_problem : Tool_call_input.parse_error
      }

let projection_of_function_call item =
  let* {Responses_function_call.call_id;name;arguments} =
    Responses_function_call.decode item in
  match Tool_call_input.parse_object arguments with
  | Ok (input, _dropped) -> Ok (Output_blocks [ ToolUse { id = call_id; name; input } ])
  | Error arguments_problem ->
    Ok
      (Unreadable_function_call
         { tool_use_id = call_id; tool_name = name; arguments; arguments_problem })
;;

let projection_of_image_generation_call item =
  match opt_bind (Json_util.assoc_member_opt "result" item) json_string_opt with
  | Some data when not (Api_common.string_is_blank data) ->
    let format_hint =
      opt_bind (Json_util.assoc_member_opt "output_format" item) json_string_opt
    in
    (match Api_common.resolve_image_output_media_type ?format_hint ~base64_data:data () with
     | Ok media_type -> Ok (Output_blocks [ Image { media_type; source = Base64 data } ])
     | Error reason -> Error ("malformed_responses_image_generation_call:" ^ reason))
  | Some _ | None -> Ok (Output_blocks [])
;;

let content_blocks_of_output_item ~drop_function_call item =
  match opt_bind (Json_util.assoc_member_opt "type" item) json_string_opt with
  | Some "message" -> Ok (Output_blocks (content_blocks_of_output_message item))
  | Some "reasoning" ->
    Result.map (fun blocks -> Output_blocks blocks) (content_blocks_of_reasoning_item item)
  | Some "function_call" when drop_function_call -> Ok (Output_blocks [])
  | Some "function_call" -> projection_of_function_call item
  | Some "image_generation_call" -> projection_of_image_generation_call item
  | Some _ ->
    (* Responses output items are an extensible set. Hosted-tool items such as
       web-search calls are valid non-content for this parser; preserve later
       message/reasoning/function_call items instead of failing the whole
       response because OpenAI added a new output item type. A function_call
       without its identity still fails closed above. *)
    Ok (Output_blocks [])
  | None -> Error "malformed_responses_output_item:missing_type"
;;

(* [tool_calls] counts the function calls kept so far, readable or not, so an
   unreadable call takes the place the output gave it among them. *)
let content_and_replay_of_output ~drop_function_call output =
  let rec loop content_rev groups_rev unreadable_rev tool_calls = function
    | [] ->
      let content = List.rev content_rev |> List.concat in
      let* replay = Response_replay.make ~content (List.rev groups_rev) in
      Ok (content, replay, List.rev unreadable_rev)
    | item :: rest ->
      let* projection = content_blocks_of_output_item ~drop_function_call item in
      let blocks, unreadable_rev, tool_calls =
        match projection with
        | Output_blocks blocks ->
          let readable_calls =
            List.length
              (List.filter
                 (function
                   | ToolUse _ -> true
                   | Text _ | Thinking _ | ReasoningDetails _ | RedactedThinking _
                   | ToolResult _ | ToolReference _ | Image _ | Document _ | Audio _ -> false)
                 blocks)
          in
          blocks, unreadable_rev, tool_calls + readable_calls
        | Unreadable_function_call { tool_use_id; tool_name; arguments; arguments_problem } ->
          let call : Types.unreadable_tool_use =
            { tool_use_id
            ; tool_name
            ; tool_use_ordinal = tool_calls
            ; arguments
            ; arguments_problem
            ; arguments_assembly = None
            }
          in
          [], call :: unreadable_rev, tool_calls + 1
      in
      let* kind =
        match opt_bind (Json_util.assoc_member_opt "type" item) json_string_opt with
        | Some "message" ->
          let fields = match item with `Assoc fields -> fields | _ -> [] in
          Result.map (fun phase -> Some (Response_replay.Message phase))
            (Response_replay.phase_of_fields fields)
        | Some "reasoning" -> Ok (Some Response_replay.Reasoning)
        | Some "function_call" -> Ok (Some Response_replay.Function_call)
        | Some "image_generation_call" -> Ok (Some Response_replay.Image_generation)
        | Some _ | None -> Ok None in
      let groups_rev = match kind, blocks with
        | Some (Response_replay.Message _ as kind), _
        | Some kind, (_ :: _) -> {Response_replay.kind; content_count=List.length blocks} :: groups_rev
        | Some (Reasoning | Function_call | Image_generation), [] | None, _ -> groups_rev in
      loop (blocks :: content_rev) groups_rev unreadable_rev tool_calls rest
  in
  loop [] [] [] 0 output
;;

let usage_of_response_json json =
  match Json_util.assoc_member_opt "usage" json with
  | Some (`Assoc fields) ->
    let member_int key =
      opt_bind (List.assoc_opt key fields) json_int_opt
      |> Option.map Json_util.clamp_non_negative
    in
    let input_tokens = member_int "input_tokens" |> Option.value ~default:0 in
    let output_tokens = member_int "output_tokens" |> Option.value ~default:0 in
    let cache_write_tokens, cached_tokens =
      match List.assoc_opt "input_tokens_details" fields with
      | Some (`Assoc detail_fields) ->
        ( opt_bind (List.assoc_opt "cache_write_tokens" detail_fields) json_int_opt
          |> Option.map Json_util.clamp_non_negative
          |> Option.value ~default:0
        , opt_bind (List.assoc_opt "cached_tokens" detail_fields) json_int_opt
          |> Option.map Json_util.clamp_non_negative
          |> Option.value ~default:0 )
      | Some (`List _ | `String _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null)
      | None -> 0, 0
    in
    Some
      { input_tokens
      ; output_tokens
      ; cache_creation_input_tokens = cache_write_tokens
      ; cache_read_input_tokens = cached_tokens
      ; cost_usd = None
      }
  | Some (`List _ | `String _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null) | None ->
    None
;;

let cache_write_breakdown_of_usage_fields fields =
  match List.assoc_opt "input_tokens_details" fields with
  | Some (`Assoc detail_fields) ->
    (match List.assoc_opt "cache_write_tokens_details" detail_fields with
     | Some (`Assoc ttl_fields) ->
       let count key =
         opt_bind (List.assoc_opt key ttl_fields) json_int_opt
         |> Option.map Json_util.clamp_non_negative
       in
       let default_tokens, extended_tokens = count "ttl_30m_tokens", count "ttl_12h_tokens" in
       (match default_tokens, extended_tokens with
        | None, None -> None
        | Some _, _ | _, Some _ ->
          Some
            { Types.provider_default_input_tokens = Option.value default_tokens ~default:0
            ; one_hour_input_tokens = 0
            ; twelve_hour_input_tokens = Option.value extended_tokens ~default:0
            })
     | Some (`List _ | `String _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null)
     | None -> None)
  | Some (`List _ | `String _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null)
  | None -> None
;;

let telemetry_of_response_json json =
  match Json_util.assoc_member_opt "usage" json with
  | Some (`Assoc fields) ->
    let reasoning_tokens =
      match List.assoc_opt "output_tokens_details" fields with
      | Some (`Assoc detail_fields) ->
        opt_bind (List.assoc_opt "reasoning_tokens" detail_fields) json_int_opt
        |> Option.map Json_util.clamp_non_negative
      | Some (`List _ | `String _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null)
      | None -> None
    in
    let cache_creation_input_tokens, cache_read_input_tokens =
      match List.assoc_opt "input_tokens_details" fields with
      | Some (`Assoc detail_fields) ->
        ( opt_bind (List.assoc_opt "cache_write_tokens" detail_fields) json_int_opt
          |> Option.map Json_util.clamp_non_negative
        , opt_bind (List.assoc_opt "cached_tokens" detail_fields) json_int_opt
          |> Option.map Json_util.clamp_non_negative )
      | Some (`List _ | `String _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null)
      | None -> None, None
    in
    Some
      (Types.with_reported_cache_usage
         ~cache_creation_input_tokens
         ~cache_read_input_tokens
         (Some
            { Types.default_inference_telemetry with
              reasoning_tokens
            ; cache_write_breakdown = cache_write_breakdown_of_usage_fields fields
            }))
  | Some (`List _ | `String _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null) | None ->
    None
;;

type lifecycle_observation =
  | Observed_status of Responses_stop_reason.status
  | Ambiguous_envelope
  | Unreadable_json

type parsed_response =
  { response : Types.api_response
  ; lifecycle : lifecycle_observation
  }

type parse_error =
  { detail : string
  ; lifecycle : lifecycle_observation
  }

let lifecycle_observation = function
  | `Assoc fields ->
    let values name =
      List.filter_map (fun (key, value) -> if String.equal key name then Some value else None) fields
    in
    (match values "status", values "error" with
     | [ `String status ], ([] | [ `Null ]) ->
       Observed_status (Responses_stop_reason.status_of_wire status)
     | _ -> Ambiguous_envelope)
  | `List _ | `String _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null ->
    Ambiguous_envelope
;;

let response_status json =
  opt_bind (Json_util.assoc_member_opt "status" json) json_string_opt

let response_incomplete_reason json =
  match Json_util.assoc_member_opt "incomplete_details" json with
  | Some details -> opt_bind (Json_util.assoc_member_opt "reason" details) json_string_opt
  | None -> None
;;

let response_failed_message json =
  match Json_util.assoc_member_opt "error" json with
  | Some error -> opt_bind (Json_util.assoc_member_opt "message" error) json_string_opt
  | None -> None
;;

let stop_reason_of_response_json ~has_tool_calls json =
  match
    Responses_stop_reason.of_status
      ~status:(response_status json)
      ~incomplete_reason:(response_incomplete_reason json)
      ~failed_message:(response_failed_message json)
      ~has_tool_calls
  with
  | Some stop_reason ->
    Ok (Stop_reason_wire.with_refusal
          ~has_refusal:(Responses_stop_reason.has_refusal json) stop_reason)
  | None -> Error "malformed_openai_responses:missing_status"
;;

let parse_response_with_json ?on_terminal json_str =
  try
    let json = Json_util.from_string_bounded_exn json_str in
    let lifecycle = lifecycle_observation json in
    Option.iter (fun observe ->
      match Responses_lifecycle.response json with
      | Ok envelope when Responses_lifecycle.terminal envelope -> observe ()
      | Ok _ | Error _ -> ()) on_terminal;
    let parsed = match Json_util.assoc_member_opt "error" json with
    | Some (`Assoc fields) ->
      let message =
        opt_bind (List.assoc_opt "message" fields) json_string_opt
        |> Option.value ~default:"Unknown API error"
      in
      Error message
    | Some (`String message) -> Error message
    | Some (`List _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null) | None ->
      let output =
        match Json_util.assoc_member_opt "output" json with
        | Some (`List items) -> items
        | Some (`Assoc _ | `String _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null)
        | None -> []
      in
      (* Terminal [incomplete]/[failed] responses may carry a partial [function_call]
         item; do not expose it as a dangling ToolUse that the pipeline would try to
         execute or repair. Drop such blocks so the stop reason dominates. *)
      let status =
        opt_bind (Json_util.assoc_member_opt "status" json) json_string_opt
        |> Option.value ~default:""
      in
      let drop_function_call =
        match String.lowercase_ascii status with
        | "incomplete" | "failed" -> true
        | _ -> false
      in
      let* content, replay, unreadable_tool_uses =
        content_and_replay_of_output ~drop_function_call output
      in
      let has_tool_calls =
        List.exists
          (function
            | ToolUse _ -> true
            | Text _
            | Thinking _
            | ReasoningDetails _
            | RedactedThinking _
            | ToolReference _
            | ToolResult _
            | Image _
            | Document _
            | Audio _ -> false)
          content
        || unreadable_tool_uses <> []
      in
      let* stop_reason = stop_reason_of_response_json ~has_tool_calls json in
      let model =
        opt_bind (Json_util.assoc_member_opt "model" json) json_string_opt
        |> Option.value ~default:""
      in
      let response =
        { id =
            opt_bind (Json_util.assoc_member_opt "id" json) json_string_opt
            |> Option.value ~default:""
        ; model
        ; unreadable_tool_uses
        ; stop_reason
        ; content
        ; usage = usage_of_response_json json
        ; telemetry = Some
            { (Types.with_reported_model ~model
                 (telemetry_of_response_json json)) with response_replay = Some replay }
        }
      in
      Ok (json, { response; lifecycle })
    in
    Result.map_error (fun detail -> ({ detail; lifecycle } : parse_error)) parsed
  with
  | Yojson.Json_error msg ->
    Error { detail = "JSON parse error: " ^ msg; lifecycle = Unreadable_json }
;;

let parse_response_result body = parse_response_with_json body |> Result.map snd

[@@@coverage off]

let%test "responses input_items_of_message maps audio MIME, document sources, and tool call_id" =
  let open Yojson.Safe.Util in
  let long_id = "call_agent_core_0123456789abcdef0123456789abcdef_999_13" in
  let user_items =
    input_items_of_message
      (Types.make_message ~role:User
         [ Types.Audio { media_type = "audio/wav"; source = Types.Base64 "YWJj" }
         ; Types.Document { media_type = "application/pdf"; source = Types.File_id "file-1" }
         ; Types.Document
             { media_type = "application/pdf"
             ; source = Types.Url "https://example.test/doc.pdf"
             }
         ])
  in
  let assistant_item =
    input_items_of_message
      (Types.make_message ~role:Assistant
         [ Types.ToolUse { id = long_id; name = "bash"; input = `Assoc [] } ])
    |> List.hd
  in
  let tool_item =
    input_items_of_message (Types.tool_result_msg ~tool_use_id:long_id ~content:"ok" ())
    |> List.hd
  in
  let wire_call_id = assistant_item |> member "call_id" |> to_string in
  let wire_output_id = tool_item |> member "call_id" |> to_string in
  match user_items with
  | [ user_msg ] ->
    (match user_msg |> member "content" |> to_list with
     | [ audio_part; file_id_part; file_url_part ] ->
       audio_part |> member "input_audio" |> member "format" |> to_string = "wav"
       && file_id_part |> member "file_id" |> to_string = "file-1"
       && file_url_part |> member "file_url" |> to_string = "https://example.test/doc.pdf"
       && String.length wire_call_id <= Tool_call_id_wire.openai_max_length
       && String.equal wire_call_id wire_output_id
     | [] | [ _ ] | [ _; _ ] | _ :: _ :: _ :: _ :: _ -> false)
  | [] | _ :: _ :: _ -> false
;;
