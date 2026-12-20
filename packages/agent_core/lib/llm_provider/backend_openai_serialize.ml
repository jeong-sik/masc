(** OpenAI-compatible request serialization.

    Converts agent_core Types (content blocks, messages, tools) into
    Openai Chat Completions API JSON format.

    @since 0.92.0 extracted from Backend_openai *)

open Types

(* agent-core boundary — chat-template thinking-token injection (SSOT for both backends).

   The chat-template thinking token is pure system-prompt content, not a
   provider-native request field. Ollama and the OpenAI-compat wire both build
   their system message from [config.system_prompt], so the token is injected
   here once. Before this was shared, [backend_ollama] injected the token while
   the OpenAI-compat request builder silently dropped it: the same catalog row
   toggled thinking on Ollama but not on the OpenAI-compat wire, so the model
   could return a blank-content 200 that parsed as an empty turn (the empty-turn
   storm downstream). Keeping the injection in one place stops the two backends
   from diverging again. *)
let with_chat_template_thinking_token ~token = function
  | Some prompt when not (Api_common.string_is_blank prompt) ->
    let trimmed = String.trim prompt in
    if String.starts_with ~prefix:token trimmed then trimmed else token ^ "\n" ^ trimmed
  | _ -> token
;;

(* Resolve explicit request intent without reading backend-specific environment
   state.  Each backend supplies its own default at the call site. *)
let thinking_requested ~default (config : Provider_config.t) =
  match config.enable_thinking with
  | Some true -> true
  | Some false -> false
  | None -> default
;;

let%test "explicit thinking flag wins the backend default" =
  let disabled =
    Provider_config.make
      ~kind:Provider_config.Ollama
      ~model_id:"m"
      ~base_url:"u"
      ~enable_thinking:false
      ()
  in
  let enabled = { disabled with enable_thinking = Some true } in
  (not (thinking_requested ~default:true disabled))
  && thinking_requested ~default:false enabled
;;

let%test "absent thinking flag uses only the caller default" =
  let config =
    Provider_config.make ~kind:Provider_config.Ollama ~model_id:"m" ~base_url:"u" ()
  in
  thinking_requested ~default:true config
  && not (thinking_requested ~default:false config)
;;

(* [true] when the resolved capabilities declare a [Chat_template_token] and
   thinking is requested — i.e. the token must be injected into the system turn.
   Ollama also uses this to omit the native [think] field for these rows. *)
let chat_template_thinking_active ~thinking_requested ~(caps : Capabilities.capabilities) =
  thinking_requested
  && Option.is_some
       (Capability_vocab.token_of_thinking_control_format caps.thinking_control_format)
;;

(* [config.system_prompt] with the chat-template thinking token prepended when
   [chat_template_thinking_active]; otherwise unchanged. When there is no prior
   system prompt the token becomes the system turn on its own. *)
let system_prompt_with_thinking_token
      ~thinking_requested
      ~(config : Provider_config.t)
      ~(caps : Capabilities.capabilities)
  =
  match
    Capability_vocab.token_of_thinking_control_format caps.thinking_control_format
  with
  | Some token when thinking_requested ->
    Some (with_chat_template_thinking_token ~token config.system_prompt)
  | Some _ | None -> config.system_prompt
;;

let%test
    "agent-core boundary: Chat_template_token + enable_thinking injects the token on the \
     OpenAI-compat side"
  =
  let caps =
    { Capabilities.ollama_capabilities with
      thinking_control_format = Capabilities.Chat_template_token "<THINK>"
    }
  in
  let config =
    Provider_config.make
      ~kind:Provider_config.OpenAI_compat
      ~model_id:"m"
      ~base_url:"u"
      ~system_prompt:"Base prompt."
      ~enable_thinking:true
      ~model_capabilities_override:caps
      ()
  in
  match system_prompt_with_thinking_token ~thinking_requested:true ~config ~caps with
  | Some s -> String.starts_with ~prefix:"<THINK>" s
  | None -> false
;;

let%test "agent-core boundary: a non-token model leaves the system prompt byte-identical" =
  let config =
    Provider_config.make
      ~kind:Provider_config.OpenAI_compat
      ~model_id:"m"
      ~base_url:"u"
      ~system_prompt:"Base prompt."
      ~enable_thinking:true
      ()
  in
  (* Ollama_think is not a token format, so no injection. *)
  system_prompt_with_thinking_token
    ~thinking_requested:true
    ~config
    ~caps:Capabilities.ollama_capabilities
  = Some "Base prompt."
;;

let%test "agent-core boundary: enable_thinking=false does not inject the token" =
  let caps =
    { Capabilities.ollama_capabilities with
      thinking_control_format = Capabilities.Chat_template_token "<THINK>"
    }
  in
  let config =
    Provider_config.make
      ~kind:Provider_config.OpenAI_compat
      ~model_id:"m"
      ~base_url:"u"
      ~system_prompt:"Base prompt."
      ~enable_thinking:false
      ~model_capabilities_override:caps
      ()
  in
  system_prompt_with_thinking_token ~thinking_requested:false ~config ~caps
  = Some "Base prompt."
;;

let%test "agent-core boundary follow-up: OpenAI-compatible default stays provider-local" =
  let caps =
    { Capabilities.ollama_capabilities with
      thinking_control_format = Capabilities.Chat_template_token "<THINK>"
    }
  in
  let config =
    Provider_config.make
      ~kind:Provider_config.OpenAI_compat
      ~model_id:"m"
      ~base_url:"u"
      ~system_prompt:"Base prompt."
      ~model_capabilities_override:caps
      ()
  in
  let requested = thinking_requested ~default:false config in
  system_prompt_with_thinking_token ~thinking_requested:requested ~config ~caps
  = Some "Base prompt."
;;

let tool_calls_to_openai_json blocks =
  blocks
  |> List.filter_map (function
    | ToolUse { id; name; input } ->
      Some
        (`Assoc
            [ "id", `String (Tool_call_id_wire.wire_id_for_openai id)
            ; "type", `String "function"
            ; ( "function"
              , `Assoc
                  [ "name", `String name
                  ; "arguments", `String (Yojson.Safe.to_string input)
                  ] )
            ])
    | Text _
    | Thinking _
    | ReasoningDetails _
    | RedactedThinking _
    | ToolReference _
    | ToolResult _
    | Image _
    | Document _
    | Audio _ -> None)
;;

(** Ollama variant: arguments as raw JSON object, not string.
    Ollama's yyjson parser treats a stringified object as literal text
    and fails with "can't find closing '}' symbol" on subsequent turns. *)
let tool_calls_to_ollama_json blocks =
  blocks
  |> List.filter_map (function
    | ToolUse { id; name; input } ->
      Some
        (`Assoc
            [ "id", `String id
            ; "type", `String "function"
            ; "function", `Assoc [ "name", `String name; "arguments", input ]
            ])
    | Text _
    | Thinking _
    | ReasoningDetails _
    | RedactedThinking _
    | ToolReference _
    | ToolResult _
    | Image _
    | Document _
    | Audio _ -> None)
;;

type openai_audio_format =
  | Audio_wav
  | Audio_mp3
  | Audio_ogg
  | Audio_flac
  | Audio_webm
  | Audio_aac
  | Audio_m4a
  | Audio_opus
  | Audio_pcm16

let openai_audio_format_to_string = function
  | Audio_wav -> "wav"
  | Audio_mp3 -> "mp3"
  | Audio_ogg -> "ogg"
  | Audio_flac -> "flac"
  | Audio_webm -> "webm"
  | Audio_aac -> "aac"
  | Audio_m4a -> "m4a"
  | Audio_opus -> "opus"
  | Audio_pcm16 -> "pcm16"
;;

let normalize_audio_mime_type media_type =
  let base =
    match String.index_opt media_type ';' with
    | Some idx -> String.sub media_type 0 idx
    | None -> media_type
  in
  base |> String.trim |> String.lowercase_ascii
;;

let openai_audio_format_of_media_type media_type =
  match normalize_audio_mime_type media_type with
  | "audio/wav" | "audio/x-wav" | "audio/wave" | "audio/vnd.wave" | "wav" ->
    Ok Audio_wav
  | "audio/mp3" | "audio/mpeg" | "audio/x-mpeg" | "audio/mpeg3" | "mp3" ->
    Ok Audio_mp3
  | "audio/ogg" | "application/ogg" | "audio/x-ogg" | "ogg" -> Ok Audio_ogg
  | "audio/flac" | "audio/x-flac" | "flac" -> Ok Audio_flac
  | "audio/webm" | "webm" -> Ok Audio_webm
  | "audio/aac" | "audio/x-aac" | "aac" -> Ok Audio_aac
  | "audio/mp4" | "audio/m4a" | "audio/x-m4a" | "m4a" -> Ok Audio_m4a
  | "audio/opus" | "opus" -> Ok Audio_opus
  | "audio/pcm" | "audio/l16" | "pcm16" -> Ok Audio_pcm16
  | _ -> Error media_type
;;

let openai_audio_format_wire ~backend media_type =
  match openai_audio_format_of_media_type media_type with
  | Ok fmt -> openai_audio_format_to_string fmt
  | Error raw ->
    invalid_arg
      (Printf.sprintf "%s does not support audio media_type %S" backend raw)
;;

let openai_content_parts_of_blocks blocks =
  blocks
  |> List.filter_map (function
    | Text s ->
      Some (`Assoc [ "type", `String "text"; "text", `String (Utf8_sanitize.sanitize s) ])
    | Image { media_type; source } -> (
      (* The three carriers the closed media_source names map to the
         three wire forms the chat surface documents: an inline base64 data
         URL, an external https URL passed through as the image_url, and a
         Files API reference as {"type":"file","file_id":…} — file_id and
         inline data are mutually exclusive on the wire. [Url] and [File_id]
         carry the URL or the file id verbatim for the two reference forms; the
         base64_data_url below still rejects them, which is what kept these
         sources dead until the catalog gained a Files surface. *)
      match source with
      | Url url ->
        Some (`Assoc [ "type", `String "image_url"; "image_url", `Assoc [ "url", `String url ] ])
      | File_id file_id ->
        Some (`Assoc [ "type", `String "file"; "file", `Assoc [ "file_id", `String file_id ] ])
      | Base64 _ ->
        let url =
          Api_common.base64_media_data_url
            ~backend:"openai_chat"
            ~block:"image"
            ~media_type
            source
        in
        Some
          (`Assoc
              [ "type", `String "image_url"; "image_url", `Assoc [ "url", `String url ] ]))
    | Document { media_type; source } ->
      (* agent-core boundary — a document is not an image. Chat Completions
         accepts either a Files API [file_id] or an inline base64 [file_data]
         URL inside the [file] object; URL references have no Chat Completions
         document carrier and fail closed explicitly. *)
      (match source with
       | File_id file_id ->
         Some
           (`Assoc
               [ "type", `String "file"; "file", `Assoc [ "file_id", `String file_id ] ])
       | Url _ ->
         Api_common.unsupported_media_source
           ~backend:"openai_chat"
           ~block:"document"
           source
       | Base64 _ ->
         let file_data =
           Api_common.base64_media_data_url
             ~backend:"openai_chat"
             ~block:"document"
             ~media_type
             source
         in
         Some
           (`Assoc
               [ "type", `String "file"
               ; "file", `Assoc [ "file_data", `String file_data ]
               ]))
    | Audio { media_type; source } ->
      let format = openai_audio_format_wire ~backend:"openai_chat" media_type in
      let data =
        Api_common.base64_media_payload
          ~backend:"openai_chat"
          ~block:"audio"
          source
      in
      Some
        (`Assoc
            [ "type", `String "input_audio"
            ; "input_audio", `Assoc [ "data", `String data; "format", `String format ]
            ])
    | Thinking _ | ReasoningDetails _ | RedactedThinking _ | ToolUse _ | ToolReference _ | ToolResult _ ->
      None)
;;

let assistant_text_content_of_blocks blocks =
  blocks
  |> List.filter_map (function
    | Text s -> Some (Utf8_sanitize.sanitize s)
    | Thinking _
    | ReasoningDetails _
    | RedactedThinking _
    | ToolUse _
    | ToolReference _
    | ToolResult _
    | Image _
    | Document _
    | Audio _ -> None)
  |> String.concat "\n"
;;

let assistant_reasoning_content_of_blocks blocks =
  blocks
  |> List.filter_map (function
    | Thinking { content; _ } when not (Api_common.string_is_blank content) ->
      Some (Utf8_sanitize.sanitize content)
    | Thinking _ -> None
    | ReasoningDetails { reasoning_content; details } ->
      let text = reasoning_details_text ~reasoning_content ~details in
      if Api_common.string_is_blank text then None else Some (Utf8_sanitize.sanitize text)
    | Text _
    | RedactedThinking _
    | ToolUse _
    | ToolReference _
    | ToolResult _
    | Image _
    | Document _
    | Audio _ -> None)
  |> String.concat ""
;;

let assistant_reasoning_details_of_blocks blocks =
  let details =
    blocks
    |> List.concat_map (function
      | ReasoningDetails { details; _ } ->
        List.map (fun (detail : reasoning_detail) -> detail.raw) details
      | Text _
      | Thinking _
      | RedactedThinking _
      | ToolUse _
      | ToolReference _
      | ToolResult _
      | Image _
      | Document _
      | Audio _ -> [])
  in
  match details with
  | [] -> None
  | _ :: _ -> Some details
;;

(* Replay carrier for content_chunks rows (mistral-large-4): the endpoint
   takes the assistant trace back as the same chunk-object list it produced
   and answers 422 to a reasoning_content member (probed live 2026-11-06),
   so replay renders Thinking as a thinking chunk ahead of the text chunks
   instead of using the reasoning side-channel. *)
let assistant_chunk_list_content_of_blocks blocks =
  let thinking =
    blocks
    |> List.filter_map (function
         | Thinking { content; _ } when not (Api_common.string_is_blank content) ->
           Some (Utf8_sanitize.sanitize content)
         | Thinking _ -> None
         | ReasoningDetails _
         | RedactedThinking _
         | Text _
         | ToolUse _
         | ToolReference _
         | ToolResult _
         | Image _
         | Document _
         | Audio _ -> None)
    |> String.concat ""
  in
  let text_chunks =
    blocks
    |> List.filter_map (function
         | Text text when not (Api_common.string_is_blank text) ->
           Some (`Assoc [ "type", `String "text"; "text", `String (Utf8_sanitize.sanitize text) ])
         | Text _ -> None
         | Thinking _
         | ReasoningDetails _
         | RedactedThinking _
         | ToolUse _
         | ToolReference _
         | ToolResult _
         | Image _
         | Document _
         | Audio _ -> None)
  in
  if thinking = "" && text_chunks = [] then None
  else
    let thinking_chunk =
      if thinking = ""
      then []
      else
        [ `Assoc
            [ "type", `String "thinking"
            ; "thinking", `List [ `Assoc [ "type", `String "text"; "text", `String thinking ] ]
            ]
        ]
    in
    Some (`List (thinking_chunk @ text_chunks))
;;

let tool_result_content_string ~content ~content_blocks =
  match content_blocks with
  | Some blocks
    when List.exists
           (function
             | ToolReference _ -> true
             | Text _
             | Thinking _
             | ReasoningDetails _
             | RedactedThinking _
             | ToolUse _
             | ToolResult _
             | Image _
             | Document _
             | Audio _ -> false)
           blocks ->
    Utf8_sanitize.sanitize content
  | Some blocks ->
    (* Both OpenAI and Ollama tool messages accept scalar string content.
       Preserve structured canonical results as a JSON string rather than
       dropping their blocks at either wire boundary. *)
    Yojson.Safe.to_string (`List (List.map Api_common.content_block_to_json blocks))
  | None -> Utf8_sanitize.sanitize content
;;

let openai_tool_message_of_result ~tool_use_id ~content ~content_blocks =
  let content_str = tool_result_content_string ~content ~content_blocks in
  `Assoc
    [ "role", `String "tool"
    ; "tool_call_id", `String (Tool_call_id_wire.wire_id_for_openai tool_use_id)
    ; "content", `String content_str
    ]
;;

let openai_tool_messages_of_blocks blocks =
  blocks
  |> List.filter_map (function
    | ToolResult { tool_use_id; content; content_blocks; _ } ->
      Some (openai_tool_message_of_result ~tool_use_id ~content ~content_blocks)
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

let validate_tool_result_role (msg : message) =
  let has_tool_result =
    List.exists
      (function
        | ToolResult _ -> true
        | Text _
        | Thinking _
        | ReasoningDetails _
        | RedactedThinking _
        | ToolUse _
        | ToolReference _
        | Image _
        | Document _
        | Audio _ -> false)
      msg.content
  in
  match msg.role, has_tool_result, msg.content with
  | Tool, true, content
    when List.for_all
           (function
             | ToolResult _ -> true
             | Text _
             | Thinking _
             | ReasoningDetails _
             | RedactedThinking _
             | ToolUse _
             | ToolReference _
             | Image _
             | Document _
             | Audio _ -> false)
           content -> ()
  | Tool, _, _ ->
    invalid_arg
      "Backend_openai_serialize.openai_messages_of_message: role tool requires one or \
       more ToolResult blocks and no other content"
  | (User | Assistant | System), true, _ ->
    invalid_arg
      "Backend_openai_serialize.openai_messages_of_message: ToolResult requires role tool"
  | (User | Assistant | System), false, _ -> ()
;;

(* Only text and media produce Chat Completions user parts. Decide the
   shape before sanitizing any payload. The scalar form still uses the
   original block order and the shared text projection, even for [Text ""]. *)
let user_messages ~modality_priority blocks =
  let user content = [ `Assoc [ "role", `String "user"; "content", content ] ] in
  let rec select has_text = function
    | [] ->
      if has_text then user (`String (Api_common.text_blocks_to_string blocks)) else []
    | (Image _ | Document _ | Audio _) :: _ ->
      let ordered = Modality.reorder modality_priority blocks in
      user (`List (openai_content_parts_of_blocks ordered))
    | Text _ :: rest -> select true rest
    | (Thinking _ | ReasoningDetails _ | RedactedThinking _
      | ToolUse _ | ToolReference _ | ToolResult _) :: rest -> select has_text rest
  in
  select false blocks
;;

let messages_of_message_with
      ?(tool_calls_fn = tool_calls_to_openai_json)
      ?(tool_messages_fn = openai_tool_messages_of_blocks)
      ?(include_reasoning_content = false)
      ?(include_reasoning_details = false)
      ?(reasoning_wire_field = "reasoning_content")
      ?(assistant_tool_content_format = Capability_vocab.Assistant_tool_content_null)
      ?(modality_priority = Modality.Preserve_input_order)
      (msg : message)
  : Yojson.Safe.t list
  =
  validate_tool_result_role msg;
  match msg.role with
  | User -> user_messages ~modality_priority msg.content
  | Assistant ->
    let text_content = assistant_text_content_of_blocks msg.content in
    let reasoning_content =
      if include_reasoning_content
      then assistant_reasoning_content_of_blocks msg.content
      else ""
    in
    let reasoning_details =
      if include_reasoning_details
      then assistant_reasoning_details_of_blocks msg.content
      else None
    in
    let tool_calls = tool_calls_fn msg.content in
    let assistant_content =
      if Api_common.string_is_blank text_content && tool_calls <> []
      then (
        match assistant_tool_content_format with
        | Capability_vocab.Assistant_tool_content_null -> `Null
        | Capability_vocab.Assistant_tool_content_empty_string -> `String text_content)
      else `String text_content
    in
    let fields = [ "role", `String "assistant"; "content", assistant_content ] in
    let fields =
      match reasoning_details with
      | Some details -> ("reasoning_details", `List details) :: fields
      | None
        when include_reasoning_content
             && not (Api_common.string_is_blank reasoning_content) ->
        (reasoning_wire_field, `String reasoning_content) :: fields
      | None -> fields
    in
    let fields =
      if
        include_reasoning_content
        && reasoning_details <> None
        && not (Api_common.string_is_blank reasoning_content)
      then (reasoning_wire_field, `String reasoning_content) :: fields
      else fields
    in
    let fields =
      if tool_calls = [] then fields else ("tool_calls", `List tool_calls) :: fields
    in
    [ `Assoc fields ]
  | System ->
    let text = Api_common.text_blocks_to_string msg.content in
    [ `Assoc [ "role", `String "system"; "content", `String text ] ]
  | Tool ->
    msg.content
    |> tool_messages_fn
    |> (function
     | [] ->
       invalid_arg
         "Backend_openai_serialize.openai_messages_of_message: tool message projection \
          produced no results"
     | tool_msgs -> tool_msgs)
;;

let openai_messages_of_message msg =
  Tool_result_projection.with_image_followups [ msg ]
  |> List.concat_map (messages_of_message_with ~tool_calls_fn:tool_calls_to_openai_json)
;;

type history_projection =
  { messages : Yojson.Safe.t list
  ; reasoning_replay_drops : Reasoning_history_projection.reasoning_replay_drop list
  ; removed_empty_assistant_indices : int list
  }
[@@deriving show]

let content_has_reasoning =
  List.exists (function
    | Thinking _ | ReasoningDetails _ | RedactedThinking _ -> true
    | Text _ | ToolUse _ | ToolReference _ | ToolResult _ | Image _ | Document _ | Audio _ -> false)
;;

let content_has_tool_use content =
  List.exists (function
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
;;

let content_has_visible_assistant_text content =
  List.exists (function
    | Text text -> not (Api_common.string_is_blank text)
    | Thinking _
    | ReasoningDetails _
    | RedactedThinking _
    | ToolUse _
    | ToolReference _
    | ToolResult _
    | Image _
    | Document _
    | Audio _ -> false)
    content
;;

(* Returned structured reasoning is a replay carrier. The request's optional
   output-format switch is a separate contract: a declared details stream must
   not lose its already-received artifact when that switch is absent. *)
let replays_reasoning_details (dialect : Reasoning_dialect.t) =
  match dialect.streaming with
  | Reasoning_dialect.Delta_field_and_details _ -> true
  | Reasoning_dialect.No_streaming_reasoning
  | Reasoning_dialect.Delta_field _
  | Reasoning_dialect.Delta_field_either _
  | Reasoning_dialect.Template_parser ->
    (match dialect.output_wire with
     | Reasoning_dialect.Reasoning_split -> true
     | Reasoning_dialect.No_output_control -> false)
;;

let openai_assistant_has_wire_payload (dialect : Reasoning_dialect.t) content =
  let reasoning_content = assistant_reasoning_content_of_blocks content in
  let reasoning_details = assistant_reasoning_details_of_blocks content in
  let include_reasoning_details = replays_reasoning_details dialect in
  content_has_visible_assistant_text content
  || content_has_tool_use content
  || (not (Api_common.string_is_blank reasoning_content))
  || (include_reasoning_details && reasoning_details <> None)
;;

let typed_history_projection
      ?(control_lowering = Message_origin_lowering.Preserve_positions)
      ~replay_capability dialect messages =
  Reasoning_history_projection.project
    ~control_lowering
    ~assistant_has_payload:(openai_assistant_has_wire_payload dialect)
    ~reasoning_block_supported:(function
      | Thinking _ | ReasoningDetails _ -> true
      | RedactedThinking _
      | Text _
      | ToolUse _
      | ToolReference _
      | ToolResult _
      | Image _
      | Document _
      | Audio _ -> false)
    ~replay_capability
    messages
;;

(* [Inline_content_replay.of_metadata] has already verified strictly
   increasing indices against this content. Only those occurrences move to
   the scalar carrier. Keep any interleaved tool and side-channel blocks. *)
let outside_carrier blocks positions =
  let rec loop index kept remaining blocks =
    match remaining, blocks with
    | [], _ -> List.rev_append kept blocks
    | _, [] -> List.rev kept
    | next :: rest, _ :: tail when next = index ->
      loop (index + 1) kept rest tail
    | _ :: _, block :: tail ->
      loop (index + 1) (block :: kept) remaining tail
  in
  loop 0 [] positions blocks
;;

let render_history_projection
      ?(content_inline_reasoning = Capabilities.No_content_inline_reasoning)
      ?(control_lowering = Message_origin_lowering.Preserve_positions)
      ?(assistant_tool_content_format = Capability_vocab.Assistant_tool_content_null)
      dialect
      (projection : Reasoning_history_projection.t)
  =
  (* The request-side replay field mirrors the response-side streaming field:
     every dialect that names a reasoning side-channel reads and writes the
     same member (DeepSeek [reasoning_content], Ollama /v1 and OpenRouter
     [reasoning]). Emitting a fixed "reasoning_content" made replay a silent
     wire no-op on endpoints that only read "reasoning" — Ollama's
     OpenAI-compat layer maps incoming [reasoning] to the template's thinking
     slot and ignores unknown members (ollama/openai/openai.go,
     verified 2026-08-24). *)
  let reasoning_wire_field =
    match dialect.Reasoning_dialect.streaming with
    | Reasoning_dialect.Delta_field field
    | Reasoning_dialect.Delta_field_either { replayed = field; also_read = _ }
    | Reasoning_dialect.Delta_field_and_details field -> field
    | Reasoning_dialect.No_streaming_reasoning | Reasoning_dialect.Template_parser ->
      "reasoning_content"
  in
  let projected_messages =
    List.fold_left
      (fun projected (msg : Types.message) ->
         let inline_replay = match content_inline_reasoning with
           | Capabilities.No_content_inline_reasoning | Capabilities.Think_tags -> None
           | Capabilities.Think_tags_with_chat_replay ->
             (match Inline_content_replay.of_metadata ~content:msg.content msg.metadata with
              | Ok replay -> replay | Error detail -> invalid_arg detail)
           | Capabilities.Content_chunks -> None in
         let wire_message = match inline_replay with
           | None -> msg
           | Some replay -> {msg with content=outside_carrier msg.content replay.block_indices} in
         let tool_calls = tool_calls_to_openai_json wire_message.content in
         let chunk_carrier = content_inline_reasoning = Capabilities.Content_chunks in
         let include_reasoning =
           (not chunk_carrier) && content_has_reasoning wire_message.content
         in
         let include_reasoning_details =
           include_reasoning
           && replays_reasoning_details dialect
         in
         let rendered =
           messages_of_message_with
             ~tool_calls_fn:(fun _ -> tool_calls)
             ~include_reasoning_content:include_reasoning
             ~include_reasoning_details
             ~reasoning_wire_field
             ~assistant_tool_content_format
             wire_message
         in
         let rendered = match inline_replay with
           | None -> rendered
           | Some replay -> List.map (function
               | `Assoc fields -> `Assoc (("content",`String replay.Inline_content_replay.raw_content)
                   :: List.remove_assoc "content" fields)
               | other -> other) rendered in
         let rendered =
           if not chunk_carrier then rendered
           else
             match assistant_chunk_list_content_of_blocks wire_message.content with
             | Some chunks ->
               List.map (function
                   | `Assoc fields when List.assoc_opt "role" fields = Some (`String "assistant") ->
                     `Assoc (("content", chunks) :: List.remove_assoc "content" fields)
                   | other -> other)
                 rendered
             | None -> rendered
         in
         let rendered =
           match Message_origin_lowering.encode_user_boundary control_lowering ~message:msg rendered with
           | Ok messages -> messages
           | Error error -> invalid_arg (Message_origin_lowering.error_to_string error)
         in
         List.rev_append rendered projected)
      []
      (Tool_result_projection.with_image_followups projection.messages)
    |> List.rev
  in
  { messages = projected_messages
  ; reasoning_replay_drops = projection.reasoning_replay_drops
  ; removed_empty_assistant_indices = projection.removed_empty_assistant_indices
  }
;;

(* The reasoning blocks the OpenAI-compatible codecs put on the wire, and the
   ones they drop. [Backend_openai] and [Backend_glm] both serialize through
   this module, so both read this one answer. Pure — [observe] belongs to
   whoever dispatches. *)
let project_history ?(tools_present = false) config messages =
  match Reasoning_dialect.replay_capability_for_provider_config ~tools_present config with
  | Error detail ->
    Error (Reasoning_history_projection.Invalid_reasoning_target detail)
  | Ok replay_capability ->
    Result.bind
      (Message_origin_lowering.policy_for_provider_config config
       |> Result.map_error (fun error -> Reasoning_history_projection.Invalid_control_lowering error))
      (fun control_lowering ->
        typed_history_projection ~control_lowering
          ~replay_capability (Reasoning_dialect.for_provider_config config) messages)
;;

let dialect_messages_of_history
      ?(content_inline_reasoning = Capabilities.No_content_inline_reasoning)
      ?(control_lowering = Message_origin_lowering.Preserve_positions)
      ?assistant_tool_content_format
      ~replay_capability
      ~stream
      dialect
      messages
  =
  match typed_history_projection ~control_lowering ~replay_capability dialect messages with
  | Error _ as error -> error
  | Ok projection ->
    Reasoning_history_projection.observe ~component:"backend_openai" ~stream projection;
    let rendered =
      render_history_projection ~content_inline_reasoning ~control_lowering ?assistant_tool_content_format dialect projection
    in
    Ok rendered.messages
;;

(** Ollama native [/api/chat] user message serialization.
    Unlike OpenAI-compatible endpoints where [content] may be a string or an
    array of content parts, Ollama's native chat API requires [content] to be a
    plain string and carries image payloads in a separate [images] array of
    base64-encoded strings. Audio is not supported by the native endpoint and
    fails closed instead of being silently dropped.

    Returns [None] when the message carries no representable user content (e.g.
    an orphaned-tool-result message), so callers do not emit an empty
    [content:""] placeholder on the wire. *)
let ollama_unsupported_media_error ~block source =
  Printf.sprintf
    "ollama_native does not support %s media source kind %s"
    block
    (Types.media_source_wire_tag source)
;;

let ollama_native_user_message ~modality_priority content
  : (Yojson.Safe.t option, string) result
  =
  let ordered_content = Modality.reorder modality_priority content in
  let rec loop texts images = function
    | [] ->
      let text_content =
        match List.rev texts with
        | [] -> ""
        | parts -> String.concat "\n" parts
      in
      (match List.rev images with
       | [] when text_content = "" -> Ok None
       | [] -> Ok (Some (`Assoc [ "role", `String "user"; "content", `String text_content ]))
       | imgs ->
         Ok
           (Some
              (`Assoc
                  [ "role", `String "user"
                  ; "content", `String text_content
                  ; "images", `List (List.map (fun img -> `String img) imgs)
                  ])))
    | Text s :: rest -> loop (Utf8_sanitize.sanitize s :: texts) images rest
    | Image { source = Base64 data; _ } :: rest ->
      (* Ollama native /api/chat accepts base64 image payloads in the
         images field. *)
      loop texts (data :: images) rest
    | Image { source = (Url _ | File_id _) as source; _ } :: _ ->
      Error (ollama_unsupported_media_error ~block:"image" source)
    | Document { media_type; _ } :: _ ->
      (* agent-core boundary — a document is never appended to [images]
         "so vision models can attempt to process them as pages": the
         server has no way to tell the two apart, so that would be a
         silent modality change. *)
      Error
        (Printf.sprintf
           "Backend_openai_serialize.ollama_native_user_message: document block \
            (media_type %S) reached serialization; %s"
           media_type
           (Api_common.document_admission_error_to_string
              (Api_common.Document_wire_has_no_representation
                 { wire_form = Api_common.Document_unrepresentable; media_type })))
    | Audio { source; _ } :: _ ->
      Error (ollama_unsupported_media_error ~block:"audio" source)
    | (Thinking _ | ReasoningDetails _ | RedactedThinking _ | ToolUse _
      | ToolReference _ | ToolResult _) :: rest -> loop texts images rest
  in
  loop [] [] ordered_content
;;

(* Native Message.images is role-independent. Keep media with its owning tool
   occurrence instead of manufacturing a new user query. Retain all non-image
   structured blocks, including nested result structure, in scalar content. *)
let rec ollama_tool_images blocks : (Types.content_block list * string list, string) result =
  let rec split retained images = function
    | [] -> Ok (List.rev retained, List.rev images)
    | Image { source = Base64 data; _ } :: rest ->
      split retained (data :: images) rest
    | Image { source = (Url _ | File_id _) as source; _ } :: _ ->
      Error (ollama_unsupported_media_error ~block:"image" source)
    | ToolResult ({ content_blocks = Some nested; _ } as result) :: rest ->
      (match ollama_tool_images nested with
       | Error _ as err -> err
       | Ok (nested, nested_images) ->
         split
           (ToolResult { result with content_blocks = Some nested } :: retained)
           (List.rev_append nested_images images)
           rest)
    | ((Text _ | Thinking _ | ReasoningDetails _ | RedactedThinking _ | ToolUse _
       | ToolReference _ | ToolResult { content_blocks = None; _ } | Document _ | Audio _) as block)
      :: rest -> split (block :: retained) images rest
  in
  split [] [] blocks
;;

let ollama_tool_messages_of_blocks blocks =
  let rec loop messages = function
    | [] -> Ok (List.rev messages)
    | (ToolResult { content; content_blocks; _ }, Some tool_name) :: rest ->
      let content_blocks_result =
        match content_blocks with
        | None -> Ok (None, [])
        | Some blocks ->
          Result.map
            (fun (blocks, images) ->
               ( (match blocks, images with
                  | [], _ :: _ -> None
                  | [], [] | _ :: _, _ -> Some blocks)
               , images ))
            (ollama_tool_images blocks)
      in
      (match content_blocks_result with
       | Error _ as err -> err
       | Ok (content_blocks, images) ->
         let content = tool_result_content_string ~content ~content_blocks in
         let fields =
           [ "role", `String "tool"
           ; "tool_name", `String tool_name
           ; "content", `String content
           ]
         in
         let message =
           match images with
           | _ :: _ ->
             `Assoc (fields @ [ "images", `List (List.map (fun data -> `String data) images) ])
           | [] -> `Assoc fields
         in
         loop (message :: messages) rest)
    | (ToolResult { tool_use_id; _ }, None) :: _ ->
      Error
        (Printf.sprintf
           "Ollama native ToolResult identity %S has no resolved tool name"
           tool_use_id)
    | ( ( Text _
        | Thinking _
        | ReasoningDetails _
        | RedactedThinking _
        | ToolUse _
        | ToolReference _
        | Image _
        | Document _
        | Audio _ )
      , None )
      :: rest -> loop messages rest
    | (_, Some _) :: _ ->
      Error "Ollama native correlation annotated a non-ToolResult content block"
  in
  loop [] blocks
;;

let ollama_tool_block_role_contract (message : message) =
  let rec classify has_tool_use has_tool_result has_other = function
    | [] -> has_tool_use, has_tool_result, has_other
    | ToolUse _ :: rest -> classify true has_tool_result has_other rest
    | ToolResult _ :: rest -> classify has_tool_use true has_other rest
    | ( Text _
      | Thinking _
      | ReasoningDetails _
      | RedactedThinking _
      | ToolReference _
      | Image _
      | Document _
      | Audio _ )
      :: rest -> classify has_tool_use has_tool_result true rest
  in
  let has_tool_use, has_tool_result, has_other =
    classify false false false message.content
  in
  match message.role, message.content with
  | Tool, [] -> Error "Ollama native role Tool requires at least one ToolResult"
  | Tool, _ ->
    if has_tool_use || has_other
    then Error "Ollama native role Tool accepts only ToolResult blocks"
    else if not has_tool_result
    then Error "Ollama native role Tool requires at least one ToolResult"
    else Ok ()
  | (User | System | Assistant), _ ->
    if has_tool_result
    then
      Error
        (Printf.sprintf
           "Ollama native ToolResult must use role Tool, got role %s"
           (Types.role_to_string message.role))
    else if has_tool_use && message.role <> Assistant
    then
      Error
        (Printf.sprintf
           "Ollama native ToolUse must use role Assistant, got role %s"
           (Types.role_to_string message.role))
    else Ok ()
;;

let ollama_messages_of_history
      ?(control_lowering = Message_origin_lowering.Preserve_positions)
      ~modality_priority
      ~supports_image_input
      ~supports_document_input
      messages
  =
  let rec validate_content = function
    | [] -> Ok ()
    | Image _ :: _ when not supports_image_input ->
      Error "Ollama native image input is not declared by the frozen capability snapshot"
    | Document _ :: _ when not supports_document_input ->
      Error
        "Ollama native document input is not declared by the frozen capability snapshot"
    | Document _ :: _ -> Error "Ollama native wire cannot represent document input"
    | ToolResult { content_blocks = Some blocks; _ } :: rest ->
      (match validate_content blocks with
       | Error _ as error -> error
       | Ok () -> validate_content rest)
    | (Text _
      | Thinking _
      | ReasoningDetails _
      | RedactedThinking _
      | ToolUse _
      | ToolReference _
      | ToolResult { content_blocks = None; _ }
      | Image _
      | Audio _)
      :: rest -> validate_content rest
  in
  let rec validate = function
    | [] -> Ok ()
    | (message : Types.message) :: rest ->
      (match validate_content message.content with
       | Error _ as error -> error
       | Ok () ->
         (match ollama_tool_block_role_contract message with
          | Error _ as error -> error
          | Ok () -> validate rest))
  in
  match validate messages with
  | Error _ as error -> error
  | Ok () ->
    (match Tool_result_projection.of_messages messages with
     | Error error -> Error (Tool_result_projection.error_to_string error)
     | Ok projection ->
       let modality_priority = modality_priority in
       let rec render rendered = function
         | [] -> Ok (List.rev rendered |> List.concat)
         | resolved_message :: rest ->
           let msg = Tool_result_projection.original_message resolved_message in
           (match
              Tool_result_projection.content resolved_message
              |> ollama_tool_messages_of_blocks
            with
            | Error _ as error -> error
            | Ok tool_messages ->
              let wire_messages_result =
                match msg.role with
                | User ->
                  (* Native /api/chat: content is scalar; images are separate. *)
                  (match ollama_native_user_message ~modality_priority msg.content with
                   | Error _ as err -> err
                   | Ok None -> Ok tool_messages
                   | Ok (Some user_message) -> Ok (tool_messages @ [ user_message ]))
                | Assistant ->
                  let thinking = assistant_reasoning_content_of_blocks msg.content in
                  Ok
                    (messages_of_message_with
                       ~tool_calls_fn:tool_calls_to_ollama_json
                       ~tool_messages_fn:(fun _ -> tool_messages)
                       ~modality_priority
                       msg
                     |> List.map (function
                       | `Assoc fields when not (Api_common.string_is_blank thinking) ->
                         `Assoc (("thinking", `String thinking) :: fields)
                       | message -> message))
                | System | Tool ->
                  Ok
                    (messages_of_message_with
                       ~tool_calls_fn:tool_calls_to_ollama_json
                       ~tool_messages_fn:(fun _ -> tool_messages)
                       ~modality_priority
                       msg)
              in
              (match wire_messages_result with
               | Error _ as err -> err
               | Ok wire_messages ->
                 (match Message_origin_lowering.encode_user_boundary control_lowering ~message:msg wire_messages with
                  | Error error -> Error (Message_origin_lowering.error_to_string error)
                  | Ok wire_messages -> render (wire_messages :: rendered) rest)))
       in
       render [] (Tool_result_projection.messages projection))
;;

let tool_choice_to_openai_json = function
  | Auto -> `String "auto"
  | Any -> `String "required"
  | Tool name ->
    `Assoc [ "type", `String "function"; "function", `Assoc [ "name", `String name ] ]
  | None_ -> `String "none"
;;

(* Single source of truth for the OpenAI-compatible parallel-tool-call control.
   Two layers decide *whether* to disable parallel calls (low-level
   [Backend_openai_request] guards on [tools <> []]; agent-state-aware
   [Api_openai] guards on [capabilities.supports_tools]); both serialize the
   field through here so the wire shape lives in one place. OpenAI defaults to
   parallel calls, so the field is emitted only to turn them off. *)
let parallel_tool_calls_fields ~disable_parallel ~tools_present
  : (string * Yojson.Safe.t) list
  =
  if disable_parallel && tools_present then [ "parallel_tool_calls", `Bool false ] else []
;;

type tool_definition =
  { name : string
  ; description : string
  ; parameters : Yojson.Safe.t
  ; strict : bool option
  }

let invalid_tool_definition format =
  Printf.ksprintf
    (fun detail ->
       invalid_arg ("Backend_openai_serialize.tool_definition_of_json: " ^ detail))
    format
;;

let tool_definition_of_json = function
  | `Assoc fields ->
    let allowed = [ "name"; "description"; "input_schema"; "parameters"; "strict" ] in
    let names = List.map fst fields in
    let duplicate =
      List.find_opt
        (fun name -> List.length (List.filter (String.equal name) names) > 1)
        names
    in
    (match duplicate with
     | Some name -> invalid_tool_definition "duplicate field %S" name
     | None -> ());
    (match List.find_opt (fun name -> not (List.mem name allowed)) names with
     | Some name -> invalid_tool_definition "unknown field %S" name
     | None -> ());
    let name =
      match List.assoc_opt "name" fields with
      | Some (`String name) when not (String.equal (String.trim name) "") -> name
      | Some (`String _) -> invalid_tool_definition "name must not be empty"
      | Some _ -> invalid_tool_definition "name must be a string"
      | None -> invalid_tool_definition "missing field \"name\""
    in
    let description =
      match List.assoc_opt "description" fields with
      | Some (`String description) -> description
      | Some _ -> invalid_tool_definition "description must be a string"
      | None -> invalid_tool_definition "missing field \"description\""
    in
    let parameters =
      match List.assoc_opt "input_schema" fields, List.assoc_opt "parameters" fields with
      | Some (`Assoc _ as schema), None | None, Some (`Assoc _ as schema) -> schema
      | Some _, None -> invalid_tool_definition "input_schema must be a JSON object"
      | None, Some _ -> invalid_tool_definition "parameters must be a JSON object"
      | Some _, Some _ ->
        invalid_tool_definition "input_schema and parameters are mutually exclusive"
      | None, None ->
        invalid_tool_definition "missing field \"input_schema\" or \"parameters\""
    in
    let strict =
      match List.assoc_opt "strict" fields with
      | Some (`Bool strict) -> Some strict
      | Some _ -> invalid_tool_definition "strict must be a boolean"
      | None -> None
    in
    { name; description; parameters; strict }
  | _ -> invalid_tool_definition "tool must be a JSON object"
;;

(* The chat-completions function schema admits none of these at the top level
   and answers an unusable 400 for the whole request when one is present:
   "schema must have type 'object' and not have
   'oneOf'/'anyOf'/'allOf'/'enum'/'const'/'not' at the top level". Nested uses
   are fine, so this drops only the top level.

   masc emits one: [config/tools/tool_execute.toml] declares [[one_of]] blocks
   for "argv or command, not both", which the TOML reader renders as a
   top-level [oneOf]. Every other provider accepts it. Measured 2026-09-07,
   openai lanes failed 2,525 times in six hours on this alone, two keepers at
   204 and 207 consecutive failures.

   What is lost is the model's hint, not the rule. The runtime still refuses a
   call that names both -- [source_of_fields] in keeper_tool_execute_typed_input.ml,
   "names both command and argv; a call takes one form" -- and refuses one that names
   neither. So a model that gets it wrong is answered by the tool instead of
   being told in advance, and no call runs that would not have run before. *)
let openai_top_level_unsupported =
  [ "oneOf"; "anyOf"; "allOf"; "enum"; "const"; "not" ]
;;

let strip_unsupported_top_level_keywords schema =
  match schema with
  | `Assoc fields
    when List.exists (fun (k, _) -> List.mem k openai_top_level_unsupported) fields ->
    `Assoc
      (List.filter (fun (k, _) -> not (List.mem k openai_top_level_unsupported)) fields)
  | other -> other
;;

let tool_definition_fields definition =
  [ "name", `String definition.name
  ; "description", `String definition.description
  ; "parameters", strip_unsupported_top_level_keywords definition.parameters
  ]
  @
  match definition.strict with
  | Some strict -> [ "strict", `Bool strict ]
  | None -> []
;;

(* Provider-compat projection (#34033): providers requiring the conformant
   subset receive parameter schemas with enum values folded into descriptions
   and oneOf/anyOf/allOf removed recursively. Variants are not selected or
   merged: a schema whose type exists only inside a combinator loses that
   type information, while sibling fields remain. The dispatcher's [[params]]
   validation stays authoritative for accepted tool inputs. *)
let conformant_schema_value json =
  let vocabulary_note values =
    let vocabulary =
      List.map
        (function
         | `String s -> s
         | other -> Yojson.Safe.to_string other)
        values
    in
    Types.enum_vocabulary_text vocabulary
  in
  let rec walk value =
    match value with
    | `Assoc fields ->
      (* Read the vocabulary BEFORE the filter drops it: the note keeps the
         enum's information in prose, which conformant schemas still allow. *)
      let enum_note =
        match List.assoc_opt "enum" fields with
        | Some (`List values) -> Some (vocabulary_note values)
        | _ -> None
      in
      let fields =
        List.filter_map
          (fun (key, v) ->
             match key with
             | "enum" | "oneOf" | "anyOf" | "allOf" -> None
             | _ -> Some (key, walk v))
          fields
      in
      let fields =
        match enum_note with
        | Some note ->
          let description =
            match List.assoc_opt "description" fields with
            | Some (`String existing) when existing <> "" -> existing ^ "; " ^ note
            | _ -> note
          in
          (* Replace the annotation: prepending it while retaining the old
             field emits duplicate JSON keys and rejects the whole request. *)
          ("description", `String description) :: List.remove_assoc "description" fields
        | None -> fields
      in
      `Assoc fields
    | `List items -> `List (List.map walk items)
    | other -> other
  in
  walk json
;;

let build_openai_tool_json tool =
  let definition = tool_definition_of_json tool in
  `Assoc
    [ "type", `String "function"; "function", `Assoc (tool_definition_fields definition) ]
;;
let conformant_tool_json tool =
  match build_openai_tool_json tool with
  | `Assoc outer -> (
    (* The wrapper's first field is ("type", "function") — a string — so the
       function member is found by name, not by the head's shape. *)
    match List.assoc_opt "function" outer with
    | Some (`Assoc fields) -> (
      match List.assoc_opt "parameters" fields with
      | Some parameters ->
        `Assoc
          (( "function"
           , `Assoc
               (("parameters", conformant_schema_value parameters)
                :: List.remove_assoc "parameters" fields) )
           :: List.remove_assoc "function" outer)
      | None -> `Assoc outer)
    | _ -> `Assoc outer)
  | other -> other
;;

[@@@coverage off]

let%test "openai_audio_format_of_media_type normalizes standard audio MIMEs and rejects unknown" =
  let cases =
    [ "audio/wav", Ok Audio_wav
    ; "AUDIO/MPEG; charset=utf-8", Ok Audio_mp3
    ; "audio/mp3", Ok Audio_mp3
    ; "audio/ogg; codecs=opus", Ok Audio_ogg
    ; "audio/flac", Ok Audio_flac
    ; "audio/webm", Ok Audio_webm
    ; "audio/invalid", Error "audio/invalid"
    ]
  in
  List.for_all
    (fun (mime, expected) -> openai_audio_format_of_media_type mime = expected)
    cases
;;

let%test "openai_content_parts_of_blocks emits normalized audio format and handles document sources" =
  let open Yojson.Safe.Util in
  let parts =
    openai_content_parts_of_blocks
      [ Audio { media_type = "audio/mpeg"; source = Types.Base64 "YWJj" }
      ; Document { media_type = "application/pdf"; source = Types.File_id "file-123" }
      ]
  in
  let url_rejected =
    match
      openai_content_parts_of_blocks
        [ Document { media_type = "application/pdf"; source = Types.Url "https://example.test/doc.pdf" } ]
    with
    | exception Invalid_argument _ -> true
    | _ -> false
  in
  match parts with
  | [ audio_part; doc_part ] ->
    audio_part |> member "input_audio" |> member "format" |> to_string = "mp3"
    && doc_part |> member "file" |> member "file_id" |> to_string = "file-123"
    && url_rejected
  | [] | [ _ ] | _ :: _ :: _ :: _ -> false
;;

let%test "openai_messages_of_message correlates remapped long tool call ids" =
  let open Yojson.Safe.Util in
  let long_id = "call_agent_core_0123456789abcdef0123456789abcdef_999_12" in
  let assistant_json =
    openai_messages_of_message
      (Types.make_message ~role:Assistant
         [ Types.ToolUse { id = long_id; name = "bash"; input = `Assoc [] } ])
    |> List.hd
  in
  let tool_json =
    openai_messages_of_message
      (Types.tool_result_msg ~tool_use_id:long_id ~content:"ok" ())
    |> List.hd
  in
  let wire_call_id =
    assistant_json |> member "tool_calls" |> to_list |> List.hd |> member "id" |> to_string
  in
  let wire_result_id = tool_json |> member "tool_call_id" |> to_string in
  String.length wire_call_id <= Tool_call_id_wire.openai_max_length
  && String.equal wire_call_id wire_result_id
;;
