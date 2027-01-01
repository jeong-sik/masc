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

let assoc_remove keys fields =
  List.filter (fun (key, _) -> not (List.mem key keys)) fields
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

let tool_choice_to_responses_json = function
  | Auto -> `String "auto"
  | Any -> `String "required"
  | None_ -> `String "none"
  | Tool name -> `Assoc [ "type", `String "function"; "name", `String name ]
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

(* ── Request ───────────────────────────────────────────── *)

let nonblank = function
  | Some text when not (Api_common.string_is_blank text) -> Some text
  | Some _ | None -> None
;;

let projected_history ~stream ~tools_present config messages =
  match project_history ~tools_present config messages with
  | Error error ->
    invalid_arg
      ("Backend_openai_responses.build_request: "
       ^ Reasoning_history_projection.error_to_string error)
  | Ok projection ->
    Reasoning_history_projection.observe
      ~component:"backend_openai_responses"
      ~stream
      projection;
    projection.messages
;;

(* The system prompt as the first input item or as [instructions]
   ({!Capability_vocab.responses_system_prompt_carrier}). *)
let system_prompt ~continues (config : Provider_config.t) (caps : Capabilities.capabilities) =
  match nonblank config.system_prompt, caps.responses_system_prompt_carrier with
  | None, _ -> [], []
  | Some prompt, Responses_developer_message when not continues ->
    [ Responses_input.developer_prompt prompt ], []
  | Some prompt, (Responses_developer_message | Responses_instructions) ->
    [], [ "instructions", `String (Utf8_sanitize.sanitize prompt) ]
;;

(* The input as JSON and the field that asks for its caching. A breakpoint goes
   before the turn's own context, so that context is not billed as a cache
   write. Without one, explicit mode turns the automatic write off, which is
   what a request that wants no caching asks for. *)
let cached_input ~continues ~prompt (config : Provider_config.t) (caps : Capabilities.capabilities)
      messages
  =
  let read messages = Responses_input.of_history messages in
  let plain items = List.map Responses_input.to_json items in
  let explicit = [ "prompt_cache_options", `Assoc [ "mode", `String "explicit" ] ] in
  match caps.supports_explicit_cache_opt_out, config.cache_system_prompt with
  | false, _ -> plain (prompt @ read messages), []
  | true, false -> plain (prompt @ read messages), explicit
  | true, true ->
    let standing, turn_local =
      if continues
      then messages, []
      else
        Prompt_cache_boundary.split ~prior_outside:Only_anchors messages
        |> Option.value ~default:(messages, [])
    in
    let standing = prompt @ read standing in
    let turn_local = read turn_local in
    let marked =
      match turn_local with
      | [] -> None
      | _ :: _ -> Responses_input.mark_last standing
    in
    (match marked with
     | Some marked -> marked @ plain turn_local, explicit
     | None -> plain (standing @ turn_local), [])
;;

let reasoning_control_fields dialect (config : Provider_config.t) =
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
  | Ok control -> control.fields
  | Error rejection ->
    invalid_arg (Reasoning_dialect.request_control_rejection_to_message rejection)
;;

(* Ask for the encrypted reasoning when this request sets the reasoning, or
   already sends some back. *)
let include_fields ~reasoning_control (messages : message list) =
  let sends_opaque_reasoning =
    List.exists
      (fun (message : message) ->
         List.exists
           (function
             | RedactedThinking _ -> true
             | Text _ | Thinking _ | ReasoningDetails _ | ToolUse _ | ToolReference _
             | ToolResult _ | Image _ | Document _ | Audio _ -> false)
           message.content)
      messages
  in
  if sends_opaque_reasoning || not (List.is_empty reasoning_control)
  then [ "include", `List [ `String "reasoning.encrypted_content" ] ]
  else []
;;

(* Output-token budget (clamp WARN included) and sampling-drop policy
   (dialect WARN included) are single-sourced with the Chat Completions
   builder; Responses only renames the budget wire field to
   [max_output_tokens]. *)
let sampling_fields dialect (config : Provider_config.t) =
  let add parameter value fields =
    match value with
    | None -> fields
    | Some value ->
      Backend_openai_request.add_sampling_field dialect config parameter (`Float value) fields
  in
  []
  |> add Capabilities.Temperature config.temperature
  |> add Capabilities.Top_p config.top_p
;;

(* Same emission gate as the Chat builder
   ([Backend_openai_request.should_emit_tool_choice]): advisory [Auto]
   is suppressed when the model does not support tool_choice. Only the
   wire mapping ([tool_choice_to_responses_json]) is Responses-specific. *)
let tool_choice_fields (config : Provider_config.t) =
  if Backend_openai_request.should_emit_tool_choice config
  then (
    match config.tool_choice, Backend_openai_request.effective_tool_choice config with
    | Some choice, Some _ -> [ "tool_choice", tool_choice_to_responses_json choice ]
    | Some _, None | None, _ -> [])
  else []
;;

let image_generation_tools (config : Provider_config.t) (caps : Capabilities.capabilities) =
  match config.output_media, caps.image_output with
  | Some options, In_turn_openai_responses_tool ->
    List.iter
      (fun field ->
         Backend_openai_request.warn_capability_drop
           ~model_id:config.model_id
           ~field:("output_media." ^ field))
      (Provider_config.unsupported_image_generation_options
         ~contract:Capabilities.In_turn_openai_responses_tool
         options);
    let setting name value =
      nonblank value
      |> Option.map (fun value -> name, `String (String.trim value))
      |> Option.to_list
    in
    [ `Assoc
        ((("type", `String "image_generation") :: setting "size" options.size)
         @ setting "quality" options.quality)
    ]
  | ( Some _
    , ( No_image_output
      | In_turn_gemini_modalities
      | In_turn_openai_chat_modalities
      | In_turn_codex_item
      | In_turn_acp_chunk
      | Endpoint_images_api _ ) )
  | None, _ -> []
;;

let tools_fields (config : Provider_config.t) (caps : Capabilities.capabilities) tools =
  let tools_present = not (List.is_empty tools) in
  let disable_parallel =
    Capabilities.effective_disable_parallel_tool_use
      ~caller_disabled:config.disable_parallel_tool_use
      ~supports_parallel_tool_calls:caps.supports_parallel_tool_calls
      ~tools_present
  in
  Backend_openai_serialize.parallel_tool_calls_fields ~disable_parallel ~tools_present
  @
  match List.map responses_tool_json tools @ image_generation_tools config caps with
  | [] -> []
  | _ :: _ as tools -> [ "tools", `List tools ]
;;

let cache_session_fields config =
  match
    ( Provider_config.cache_session_wire config
    , Provider_config.validated_cache_session_key config )
  with
  | Capabilities.Prompt_cache_key, Some key -> [ "prompt_cache_key", `String key ]
  | Prompt_cache_key, None | (No_cache_session_wire | Openrouter_session_id), _ -> []
;;

let cache_retention_fields (config : Provider_config.t) (caps : Capabilities.capabilities) =
  match config.prompt_cache_retention with
  | None -> []
  | Some retention ->
    let retention = Provider_config.prompt_cache_retention_to_string retention in
    if caps.supports_explicit_cache_opt_out
    then
      invalid_arg
        (Printf.sprintf
           "Backend_openai_responses.build_request: model %S uses prompt_cache_options and \
            does not accept legacy prompt_cache_retention = %S"
           config.model_id
           retention)
    else [ "prompt_cache_retention", `String retention ]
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
  let dialect = Reasoning_dialect.for_provider_config config in
  let messages =
    projected_history ~stream ~tools_present:(not (List.is_empty tools)) config messages
  in
  let output_token_receipt =
    Backend_openai_request.output_token_receipt
      ~envelope:
        (Provider_http_codec.output_token_envelope Provider_http_codec.openai_responses)
      config
  in
  let previous_response_id = nonblank config.previous_response_id in
  let continues = Option.is_some previous_response_id in
  let prompt, instructions = system_prompt ~continues config caps in
  (* Each step below may refuse the request, so they run in this order rather
     than inside the list. *)
  let reasoning_control = reasoning_control_fields dialect config in
  let input, cache_options = cached_input ~continues ~prompt config caps messages in
  let sampling = sampling_fields dialect config in
  let tool_choice = tool_choice_fields config in
  let tools = tools_fields config caps tools in
  let cache_retention = cache_retention_fields config caps in
  let optional name to_json value =
    Option.map (fun value -> name, to_json value) value |> Option.to_list
  in
  let body =
    List.concat
      [ optional
          "truncation"
          (fun value -> `String (Provider_config.responses_truncation_to_string value))
          config.truncation
      ; optional "store" (fun value -> `Bool value) config.store
      ; cache_retention
      ; cache_session_fields config
      ; (if stream then [ "stream", `Bool true ] else [])
      ; tools
      ; tool_choice
      ; include_fields ~reasoning_control messages
      ; reasoning_control
      ; optional "text" Fun.id (response_text_config_of_config config)
      ; sampling
      ; cache_options
      ; instructions
      ; optional "previous_response_id" (fun id -> `String id) previous_response_id
      ; [ "model", `String config.model_id; "input", `List input ]
      ; optional
          "max_output_tokens"
          (fun tokens -> `Int tokens)
          (Types.output_token_receipt_effective output_token_receipt)
      ]
  in
  Request_artifact_internal.create ~payload:(`Assoc body) ~output_token_receipt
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
  | Some "function_call" when drop_function_call || not (Responses_function_call.is_complete item) ->
    Ok (Output_blocks [])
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
  let identify item =
    let string key = opt_bind (Json_util.assoc_member_opt key item) json_string_opt in
    let call_id =
      match string "type" with
      | Some "function_call" -> string "call_id"
      | Some _ | None -> None
    in
    string "id", call_id
  in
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
  if drop_function_call || Responses_item.distinct_ids ~identify output
  then loop [] [] [] 0 output
  else Error "responses_replay:invalid_block_identity"
;;

let telemetry_of_usage (usage : Types.delta_usage) =
  Types.with_reported_cache_usage
    ~cache_creation_input_tokens:usage.cache_creation_input_tokens
    ~cache_read_input_tokens:usage.cache_read_input_tokens
    (Some
       { Types.default_inference_telemetry with
         reasoning_tokens = usage.reasoning_tokens
       ; cache_write_breakdown = usage.cache_write_breakdown
       })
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
      let usage = Responses_usage.reported json in
      let response =
        { id =
            opt_bind (Json_util.assoc_member_opt "id" json) json_string_opt
            |> Option.value ~default:""
        ; model
        ; unreadable_tool_uses
        ; stop_reason
        ; content
        ; usage = Option.bind usage Responses_usage.counted
        ; telemetry = Some
            { (Types.with_reported_model ~model
                 (Option.map telemetry_of_usage usage)) with response_replay = Some replay }
        }
      in
      let module Usage = Provider_http_codec.Token_usage in
      let codec = Provider_http_codec.openai_responses in
      let response = Usage.attach codec (Usage.observe codec Usage.empty json) response in
      Ok (json, { response; lifecycle })
    in
    Result.map_error (fun detail -> ({ detail; lifecycle } : parse_error)) parsed
  with
  | Yojson.Json_error msg ->
    Error { detail = "JSON parse error: " ^ msg; lifecycle = Unreadable_json }
;;

let parse_response_result body = parse_response_with_json body |> Result.map snd
