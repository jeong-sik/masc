(** Shared vocabulary for declarative capability fields.

    This module intentionally has no dependency on {!Capabilities},
    {!Capability_manifest}, or {!Model_catalog}.  Those modules all parse the
    same operator-facing strings, so the canonical wire vocabulary must live in
    a leaf module to avoid duplicate enum tables and dependency cycles. *)

type thinking_control_format =
  | No_thinking_control
  | Thinking_object
  | Thinking_object_adaptive
  | Thinking_object_only
  | Chat_template_kwargs
  | Chat_template_token of string
  (** Thinking is toggled by emitting a chat-template token (e.g. [<|think|>])
          in the system turn. The token is catalog/manifest data carried inside
          the constructor: a [chat_template_token] wire format cannot exist
          without its token, so a tokenless declaration fails closed at load
          instead of raising per request. *)
  | Ollama_think
  | Reasoning_effort
  | Reasoning_effort_default_on
  | Reasoning_enabled

type preserve_thinking_control_format =
  | No_preserve_thinking_control
  | Chat_template_kwargs_preserve_thinking
  | Always_preserved_thinking
  | Thinking_object_clear_thinking
  (** A provider [thinking] request object whose [clear_thinking] member both
          carries the toggle and gates prior-turn reasoning replay: the server
          only echoes prior reasoning back under "preserved thinking", i.e.
          thinking active AND [clear_thinking = false]. Declaring this wire is
          what makes replay conditional; no consumer re-derives the condition
          from a provider identity. *)

type uncontrolled_reasoning =
  | Provider_default_reasoning
  | Provider_enables_reasoning

type reasoning_replay_override =
  | Default_reasoning_replay
  | Force_no_replay
  | Force_drop_without_tool_preserve_with_tool
  | Force_latest_user_turn_tool_calls
  | Force_initial_system_latest_user_turn_tool_calls
  | Force_preserve_always
  | Force_preserve_responses_text
  | Force_turn_scoped_system_context_preserve_always
  | Force_preserve_with_request_tools

type assistant_tool_content_format =
  | Assistant_tool_content_null
  | Assistant_tool_content_empty_string

(* Which Chat Completions field carries the output-token budget. Classic
   OpenAI-compatible models take [max_tokens]; OpenAI's reasoning-era models
   (gpt-5 family onward) reject that field and require
   [max_completion_tokens] — the budget then also covers the hidden reasoning
   tokens. This is a model-scoped envelope fact, not a provider brand: groq and
   the ollama-compat surface stay on the classic field. *)
type chat_output_budget_field =
  | Chat_max_tokens
  | Chat_max_completion_tokens

type responses_system_prompt_carrier =
  | Responses_instructions
  | Responses_developer_message

(* Whether the provider rejects JSON-Schema constructs (enum, oneOf/anyOf/
   allOf) inside function-parameter schemas — OpenAI's function-tool rule.
   When set, the request serializer projects each tool schema down to the
   conformant subset; the dispatcher's own parameter validation (the
   [[params]] table) stays the authority, so nothing is lost on our side. *)
type tool_schema_conformance =
  | Rich_json_schema
  | Conformant_subset_required

type reasoning_output_format =
  | No_reasoning_output_format
  | Split_reasoning_fields

(* Whether a model also embeds reasoning in the content channel, and in what
   shape. Separate from [reasoning_streaming_format], which says how reasoning
   arrives on its own channel: a model can do both at once, and minimax-m3
   does. Folding this into that axis costs the model its reasoning_details
   stream. *)
type cache_session_wire =
  | No_cache_session_wire
  | Openrouter_session_id
  | Prompt_cache_key

type prompt_cache_wire =
  | No_prompt_cache_wire
  | Openrouter_top_level_cache_control
  | Kimi_prompt_cache_options
  | Gemini_explicit_cached_content

type cache_retention =
  | Five_minutes
  | One_hour
  | In_memory
  | Twenty_four_hours

type json_schema_dialect =
  | Openai_json_schema
  | Json_object_schema

type content_inline_reasoning =
  | No_content_inline_reasoning
  | Think_tags
  | Think_tags_with_chat_replay
  (* Reasoning travels as structured chunk objects inside chat content: the
     response's message.content is a list whose thinking chunks carry the
     trace (mistral-large-4, recorded live 2026-11-06, #49352), and replay
     resends the assistant content as that same chunk list -- the endpoint
     answers 422 to a reasoning_content member. *)
  | Content_chunks

(** Structured-output tier a resolved model/provider capability advertises.

    This is the typed view the request-admission decision
    ({!Provider_config.validate_output_schema_request}) reads instead of
    branching on provider identity. It has no wire vocabulary of its own and is
    never parsed from a catalog/manifest string: it is projected from the two
    independent, already-threaded capability booleans
    [supports_structured_output] and [supports_response_format_json]
    ({!Capabilities.structured_output_support}). Keeping the tier as a closed sum
    lets the decision match all three cases exhaustively, so a new tier forces a
    compile error rather than a silent identity branch.

    - [Native_json_schema]: the provider exposes a native schema-constrained
      request field; the schema is enforced provider-side.
    - [Json_object_only]: the provider accepts JSON mode
      ([response_format = json_object]) but documents no native json_schema
      field, so a caller-supplied output schema cannot be honored on the wire.
    - [No_structured_output]: neither JSON mode nor native schema output. *)
type structured_output_support =
  | No_structured_output
  | Json_object_only
  | Native_json_schema

type reasoning_streaming_format =
  | Default_reasoning_streaming
  | No_reasoning_streaming
  | Delta_reasoning_field of string
  | Delta_reasoning_field_either of
      { replayed : string
      ; also_read : string
      }
  | Delta_reasoning_field_and_details of string
  | Template_reasoning_streaming

type sampling_parameter =
  | Temperature
  | Top_p
  | Top_k
  | Min_p
  | Presence_penalty
  | Frequency_penalty
  | Seed

(** Inference task a catalog entry declares for non-chat models (audio
    transcription, speech synthesis, image/video generation). Chat and
    completion models declare no task. *)
type task =
  | Transcription
  | Speech
  | Image_generation
  | Video_generation

type media_carrier =
  | Inline_base64
  | Remote_url
  | Provider_file_id
  | Provider_file_uri
[@@deriving show, eq]

type tool_result_media_mode =
  | Tool_media_unsupported
  | Inline_in_tool_result
  | Native_function_response_parts
  | Hoisted_user_followup
[@@deriving show, eq]

type images_api_dialect =
  | Openai_images_v1
  | Zai_images_v4
  | Xai_images_v1
  | Gemini_imagen_predict
[@@deriving show, eq]

type image_output_contract =
  | No_image_output
  | In_turn_gemini_modalities
  | In_turn_openai_responses_tool
  | In_turn_openai_chat_modalities
  | In_turn_codex_item
  | In_turn_acp_chunk
  | Endpoint_images_api of images_api_dialect
[@@deriving show, eq]

let normalize raw = String.lowercase_ascii (String.trim raw)

(** Anthropic Messages API thinking-control policy.  This is model catalog
    data, not a model-id classifier: an entry must declare which request
    shape it accepts before a thinking-enabled request is built. *)
type anthropic_thinking_control =
  | Adaptive_default
  | Adaptive_disabled_through_high
  | Adaptive_between_tools
  | Always_adaptive

let anthropic_thinking_control_table =
  [ "adaptive_default", Adaptive_default
  ; "adaptive_disabled_through_high", Adaptive_disabled_through_high
  ; "adaptive_between_tools", Adaptive_between_tools
  ; "always_adaptive", Always_adaptive
  ]
;;

let anthropic_thinking_control_values = List.map fst anthropic_thinking_control_table

let anthropic_thinking_control_of_string raw =
  List.assoc_opt (normalize raw) anthropic_thinking_control_table
;;

(** The one canonical label projection for thinking-control formats. This match
    is deliberately exhaustive: the encoder, exact decoder lookup, and
    advertised vocabulary below derive their labels from it. *)
let canonical_label_of_thinking_control_format = function
  | No_thinking_control -> "none"
  | Thinking_object -> "thinking_object"
  | Thinking_object_adaptive -> "thinking_object_adaptive"
  | Thinking_object_only -> "thinking_object_only"
  | Chat_template_kwargs -> "chat_template_kwargs"
  | Chat_template_token _ -> "chat_template_token"
  | Ollama_think -> "ollama_think"
  | Reasoning_effort -> "reasoning_effort"
  | Reasoning_effort_default_on -> "reasoning_effort_default_on"
  | Reasoning_enabled -> "reasoning_enabled"
;;

(* These formats carry no companion token and can therefore serve directly as
   exact decoder results. Their labels are always obtained from the exhaustive
   canonical projection above; this list contains no second wire vocabulary. *)
let tokenless_thinking_control_formats =
  [ No_thinking_control
  ; Thinking_object
  ; Thinking_object_adaptive
  ; Thinking_object_only
  ; Chat_template_kwargs
  ; Ollama_think
  ; Reasoning_effort
  ; Reasoning_effort_default_on
  ; Reasoning_enabled
  ]
;;

let chat_template_token_label =
  canonical_label_of_thinking_control_format (Chat_template_token "")
;;

let thinking_control_format_values =
  List.map canonical_label_of_thinking_control_format tokenless_thinking_control_formats
  @ [ chat_template_token_label ]
;;

type thinking_control_format_fields =
  { label : string
  ; token : string option
  }

type thinking_control_token_invalidity =
  | Empty_token
  | Leading_or_trailing_whitespace

type thinking_control_format_codec_error =
  | Unknown_label of string
  | Token_required
  | Token_forbidden
  | Invalid_token of
      { token : string
      ; invalidity : thinking_control_token_invalidity
      }

(* The chat-template thinking token carried by [Chat_template_token], or [None]
   for every other wire format. Exhaustive so adding a format requires an
   explicit token-policy decision. *)
let token_of_thinking_control_format = function
  | Chat_template_token token -> Some token
  | No_thinking_control
  | Thinking_object
  | Thinking_object_adaptive
  | Thinking_object_only
  | Chat_template_kwargs
  | Ollama_think
  | Reasoning_effort
  | Reasoning_effort_default_on
  | Reasoning_enabled -> None
;;

let validate_thinking_control_token token =
  let trimmed = String.trim token in
  if String.equal trimmed ""
  then Error (Invalid_token { token; invalidity = Empty_token })
  else if not (String.equal token trimmed)
  then Error (Invalid_token { token; invalidity = Leading_or_trailing_whitespace })
  else Ok token
;;

let validate_optional_thinking_control_token = function
  | None -> Ok None
  | Some token -> Result.map Option.some (validate_thinking_control_token token)
;;

(** The canonical, lossless operator representation of a thinking-control
    format. Both fields derive from exhaustive projections rather than carrying
    their own wire-label table. The public constructor can carry any string, so
    encoding validates its token and returns a typed error instead of emitting
    an invalid declaration. *)
let encode_thinking_control_format format
  : (thinking_control_format_fields, thinking_control_format_codec_error) result
  =
  Result.map
    (fun token -> { label = canonical_label_of_thinking_control_format format; token })
    (validate_optional_thinking_control_token (token_of_thinking_control_format format))
;;

(** Decode only exact canonical labels. No trimming, case folding, aliasing, or
    default selection occurs here. [thinking_control_token] is part of the same
    declaration: it is required by [chat_template_token], forbidden elsewhere,
    and retained byte-for-byte when valid. *)
let decode_thinking_control_format ({ label; token } : thinking_control_format_fields)
  : (thinking_control_format, thinking_control_format_codec_error) result
  =
  Result.bind (validate_optional_thinking_control_token token) (fun token ->
    if String.equal label chat_template_token_label
    then (
      match token with
      | None -> Error Token_required
      | Some token -> Ok (Chat_template_token token))
    else (
      match
        List.find_opt
          (fun format ->
             String.equal label (canonical_label_of_thinking_control_format format))
          tokenless_thinking_control_formats
      with
      | None -> Error (Unknown_label label)
      | Some _ when Option.is_some token -> Error Token_forbidden
      | Some format -> Ok format))
;;

(** Optional catalog/manifest declaration wrapper. Absence is preserved as
    absence; it never selects [No_thinking_control]. An orphan token is rejected
    by the same typed error as a token attached to a tokenless format. *)
let decode_optional_thinking_control_format ~label ~token
  : (thinking_control_format option, thinking_control_format_codec_error) result
  =
  match label with
  | None ->
    Result.bind (validate_optional_thinking_control_token token) (function
      | None -> Ok None
      | Some _ -> Error Token_forbidden)
  | Some label -> Result.map Option.some (decode_thinking_control_format { label; token })
;;

let thinking_control_format_codec_error_to_string = function
  | Unknown_label label ->
    Printf.sprintf
      "unknown thinking_control_format %S (canonical: %s)"
      label
      (String.concat ", " thinking_control_format_values)
  | Token_required ->
    Printf.sprintf
      "thinking_control_format %S requires a non-empty thinking_control_token"
      chat_template_token_label
  | Token_forbidden ->
    Printf.sprintf
      "thinking_control_token is only valid with thinking_control_format = %S"
      chat_template_token_label
  | Invalid_token { invalidity = Empty_token; _ } ->
    "thinking_control_token must not be empty"
  | Invalid_token { invalidity = Leading_or_trailing_whitespace; _ } ->
    "thinking_control_token must not have leading or trailing whitespace"
;;

let preserve_thinking_control_format_table =
  [ "none", No_preserve_thinking_control
  ; "chat_template_kwargs_preserve_thinking", Chat_template_kwargs_preserve_thinking
  ; "always_preserved", Always_preserved_thinking
  ; "thinking_object_clear_thinking", Thinking_object_clear_thinking
  ]
;;

let preserve_thinking_control_format_values =
  List.map fst preserve_thinking_control_format_table
;;

let preserve_thinking_control_format_of_string raw =
  match normalize raw with
  | "" -> None
  | normalized -> List.assoc_opt normalized preserve_thinking_control_format_table
;;

let%test "thinking_control_format exact codec round-trips every format" =
  List.for_all
    (fun format ->
       match encode_thinking_control_format format with
       | Error _ -> false
       | Ok encoded ->
         (match decode_thinking_control_format encoded with
          | Ok decoded -> decoded = format
          | Error _ -> false))
    (Chat_template_token "<|think|>" :: tokenless_thinking_control_formats)
;;

let%test "thinking_control_format encoder preserves the exact template token" =
  encode_thinking_control_format (Chat_template_token "<|exact token|>")
  = Ok { label = chat_template_token_label; token = Some "<|exact token|>" }
;;

let%test "thinking_control_format encoder rejects an empty public token" =
  match encode_thinking_control_format (Chat_template_token "") with
  | Error (Invalid_token { token = ""; invalidity = Empty_token }) -> true
  | Ok _ | Error (Unknown_label _) | Error (Token_required) | Error (Token_forbidden)
  | Error (Invalid_token { invalidity = Empty_token | Leading_or_trailing_whitespace; _ }) -> false
;;

let%test "thinking_control_format encoder rejects a whitespace-only public token" =
  match encode_thinking_control_format (Chat_template_token " \t ") with
  | Error (Invalid_token { token = " \t "; invalidity = Empty_token }) -> true
  | Ok _ | Error (Unknown_label _) | Error (Token_required) | Error (Token_forbidden)
  | Error (Invalid_token { invalidity = Empty_token | Leading_or_trailing_whitespace; _ }) -> false
;;

let%test "thinking_control_format encoder rejects a padded public token" =
  match encode_thinking_control_format (Chat_template_token " <|think|> ") with
  | Error
      (Invalid_token
         { token = " <|think|> "; invalidity = Leading_or_trailing_whitespace }) -> true
  | Ok _ | Error (Unknown_label _) | Error (Token_required) | Error (Token_forbidden)
  | Error (Invalid_token { invalidity = Empty_token | Leading_or_trailing_whitespace; _ }) -> false
;;

let%test "thinking_control_format canonical labels are unique" =
  List.length (List.sort_uniq String.compare thinking_control_format_values)
  = List.length thinking_control_format_values
;;

let%test "thinking_control_format decoder rejects noncanonical labels exactly" =
  List.for_all
    (fun label ->
       match decode_thinking_control_format { label; token = None } with
       | Error (Unknown_label rejected) -> String.equal rejected label
       | Ok _ | Error (Token_required) | Error (Token_forbidden) | Error (Invalid_token _) -> false)
    [ " thinking_object"
    ; "thinking_object "
    ; "Thinking_object"
    ; "thinking-object"
    ; "no_thinking_control"
    ; ""
    ]
;;

let%test "chat_template_token requires a token" =
  decode_thinking_control_format { label = chat_template_token_label; token = None }
  = Error Token_required
;;

let%test "tokenless thinking_control_format forbids a token" =
  decode_thinking_control_format
    { label = canonical_label_of_thinking_control_format Thinking_object
    ; token = Some "<|think|>"
    }
  = Error Token_forbidden
;;

let%test "chat_template_token rejects an empty token" =
  match
    decode_thinking_control_format { label = chat_template_token_label; token = Some "" }
  with
  | Error (Invalid_token { invalidity = Empty_token; _ }) -> true
  | Ok _ | Error (Unknown_label _) | Error (Token_required) | Error (Token_forbidden)
  | Error (Invalid_token { invalidity = Leading_or_trailing_whitespace; _ }) -> false
;;

let%test "chat_template_token rejects a whitespace-only token as empty" =
  match
    decode_thinking_control_format
      { label = chat_template_token_label; token = Some " \t " }
  with
  | Error (Invalid_token { token = " \t "; invalidity = Empty_token }) -> true
  | Ok _ | Error (Unknown_label _) | Error (Token_required) | Error (Token_forbidden)
  | Error (Invalid_token { invalidity = Empty_token | Leading_or_trailing_whitespace; _ }) -> false
;;

let%test "chat_template_token rejects a padded token without normalizing it" =
  match
    decode_thinking_control_format
      { label = chat_template_token_label; token = Some " <|think|> " }
  with
  | Error
      (Invalid_token
         { token = " <|think|> "; invalidity = Leading_or_trailing_whitespace }) -> true
  | Ok _ | Error (Unknown_label _) | Error (Token_required) | Error (Token_forbidden)
  | Error (Invalid_token { invalidity = Empty_token | Leading_or_trailing_whitespace; _ }) -> false
;;

let%test "optional thinking_control_format preserves absence without a default" =
  decode_optional_thinking_control_format ~label:None ~token:None = Ok None
;;

let%test "optional thinking_control_format rejects an orphan token" =
  decode_optional_thinking_control_format ~label:None ~token:(Some "<|think|>")
  = Error Token_forbidden
;;

let%test "preserve_thinking_control_format values parse through the canonical table" =
  List.for_all
    (fun raw -> Option.is_some (preserve_thinking_control_format_of_string raw))
    preserve_thinking_control_format_values
;;

let modality_priority_values =
  [ "preserve_input_order"
  ; "preserve-input-order"
  ; "preserve"
  ; "visual_first"
  ; "visual-first"
  ]
;;

let capability_fields =
  [ "max_context_tokens"
  ; "max_output_tokens"
  ; "supports_tools"
  ; "supports_tool_choice"
  ; "supports_required_tool_choice"
  ; "supports_named_tool_choice"
  ; "supports_parallel_tool_calls"
  ; "supports_function_response_parts"
  ; "assistant_tool_content_format"
  ; "chat_output_budget_field"
  ; "responses_system_prompt_carrier"
  ; "tool_schema_conformance"
  ; "supports_reasoning"
  ; "accepted_reasoning_efforts"
  ; "thinking_control_format"
  ; "thinking_control_token"
  ; "preserve_thinking_control_format"
  ; "reasoning_output_format"
  ; "reasoning_streaming_format"
  ; "content_inline_reasoning"
  ; "reasoning_replay"
  ; "supports_response_format_json"
  ; "supports_structured_output"
  ; "json_schema_dialect"
  ; "supports_multimodal_inputs"
  ; "supports_image_input"
  ; "supports_audio_input"
  ; "supports_video_input"
  ; "supports_document_input"
  ; "modality_priority"
  ; "image_output"
  ; "supports_native_streaming"
  ; "supports_system_prompt"
  ; "supports_assistant_prefill"
  ; "supports_prompt_caching"
  ; "prompt_cache_wire"
  ; "supports_explicit_cache_opt_out"
  ; "supports_deferred_tool_loading"
  ; "supports_top_k"
  ; "supports_min_p"
  ; "supports_seed"
  ; "ignored_sampling_parameters"
  ; "emits_usage_tokens"
  ; "supported_models"
  ; "supports_runtime_mcp_tools"
  ; "supports_runtime_tool_events"
  ]
;;

let task_table =
  [ "transcription", Transcription
  ; "speech", Speech
  ; "image_generation", Image_generation
  ; "video_generation", Video_generation
  ]
;;

let task_values = List.map fst task_table

let task_of_string raw =
  match normalize raw with
  | "" -> None
  | normalized -> List.assoc_opt normalized task_table
;;

let task_to_string = function
  | Transcription -> "transcription"
  | Speech -> "speech"
  | Image_generation -> "image_generation"
  | Video_generation -> "video_generation"
;;

let%test "task values parse through the canonical table" =
  List.for_all (fun raw -> Option.is_some (task_of_string raw)) task_values
;;

let%test "task round-trips through to_string and of_string" =
  List.for_all
    (fun (raw, task) ->
       task_to_string task = raw && task_of_string (task_to_string task) = Some task)
    task_table
;;

let reasoning_replay_table =
  [ "default", Default_reasoning_replay
  ; "no_replay", Force_no_replay
  ; "drop_without_tool", Force_drop_without_tool_preserve_with_tool
  ; "drop_without_tool_preserve_with_tool", Force_drop_without_tool_preserve_with_tool
  ; "latest_user_turn_tool_calls", Force_latest_user_turn_tool_calls
  ; "initial_system_latest_user_turn_tool_calls", Force_initial_system_latest_user_turn_tool_calls
  ; "preserve_always", Force_preserve_always
  ; "preserve_responses_text", Force_preserve_responses_text
  ; "turn_scoped_system_context_preserve_always", Force_turn_scoped_system_context_preserve_always
  ; "preserve_with_request_tools", Force_preserve_with_request_tools
  ]
;;

let reasoning_replay_values = List.map fst reasoning_replay_table

let reasoning_replay_override_of_string raw =
  match normalize raw with
  | "" -> None
  | normalized -> List.assoc_opt normalized reasoning_replay_table
;;

let assistant_tool_content_format_table =
  [ "null", Assistant_tool_content_null
  ; "empty_string", Assistant_tool_content_empty_string
  ]
;;

let assistant_tool_content_format_values =
  List.map fst assistant_tool_content_format_table
;;

let assistant_tool_content_format_of_string raw =
  match normalize raw with
  | "" -> None
  | normalized -> List.assoc_opt normalized assistant_tool_content_format_table
;;

let chat_output_budget_field_table =
  [ "max_tokens", Chat_max_tokens
  ; "max_completion_tokens", Chat_max_completion_tokens
  ]
;;

let chat_output_budget_field_values =
  List.map fst chat_output_budget_field_table
;;

let chat_output_budget_field_of_string raw =
  match normalize raw with
  | "" -> None
  | normalized -> List.assoc_opt normalized chat_output_budget_field_table
;;

let responses_system_prompt_carrier_table =
  [ "instructions", Responses_instructions
  ; "developer_message", Responses_developer_message
  ]
;;

let responses_system_prompt_carrier_values =
  List.map fst responses_system_prompt_carrier_table
;;

let responses_system_prompt_carrier_of_string raw =
  match normalize raw with
  | "" -> None
  | normalized -> List.assoc_opt normalized responses_system_prompt_carrier_table
;;

let tool_schema_conformance_table =
  [ "rich", Rich_json_schema
  ; "conformant", Conformant_subset_required
  ]
;;

let tool_schema_conformance_values =
  List.map fst tool_schema_conformance_table
;;

let tool_schema_conformance_of_string raw =
  match normalize raw with
  | "" -> None
  | normalized -> List.assoc_opt normalized tool_schema_conformance_table
;;

let reasoning_output_format_table =
  [ "none", No_reasoning_output_format; "split_reasoning_fields", Split_reasoning_fields ]
;;

let reasoning_output_format_values = List.map fst reasoning_output_format_table

let reasoning_output_format_of_string raw =
  match normalize raw with
  | "" -> None
  | normalized -> List.assoc_opt normalized reasoning_output_format_table
;;

let content_inline_reasoning_table =
  [ "none", No_content_inline_reasoning; "think_tags", Think_tags
  ; "think_tags_with_chat_replay", Think_tags_with_chat_replay
  ; "content_chunks", Content_chunks ]
;;

let content_inline_reasoning_values = List.map fst content_inline_reasoning_table

let content_inline_reasoning_of_string raw =
  match normalize raw with
  | "" -> None
  | normalized -> List.assoc_opt normalized content_inline_reasoning_table
;;

let reasoning_streaming_format_values =
  [ "default"
  ; "none"
  ; "template_parser"
  ; "delta:<field>"
  ; "delta:<field>|<field>"
  ; "delta_details:<field>"
  ]
;;

let reasoning_streaming_format_syntax =
  String.concat ", " reasoning_streaming_format_values
;;

let reasoning_streaming_delta_prefix = "delta:"
let reasoning_streaming_delta_details_prefix = "delta_details:"
let reasoning_streaming_field_separator = '|'

(* Both prefixes name the delta member that carries reasoning text.
   [delta_details:] additionally reads the sibling [reasoning_details] array,
   which is the only place OpenRouter puts an encrypted or signed reasoning
   item: gpt-5.5 streams [reasoning: null] with the real item in
   [reasoning_details[0]] (live probe 2026-09-10). Declaring [delta:] for such
   a model reads the null text and drops the item. *)
let fields_after_prefix ~prefix normalized =
  let prefix_len = String.length prefix in
  String.sub normalized prefix_len (String.length normalized - prefix_len)
;;

let delta_member_name field =
  if field = ""
     || String.contains field ' '
     || String.contains field reasoning_streaming_field_separator
  then None
  else Some field
;;

(* [delta:<field>|<field>] declares an endpoint that streams one model's
   reasoning under either member. OpenCode Go routes deepseek-v4.1-flash to
   upstreams that send [reasoning_content] or [reasoning] (observed
   2026-12-16..18: attempts on a row declaring [reasoning_content] failed on
   [reasoning] chunks with "chatcmpl-<uuid>" ids). The first member is read
   first and is the one replay writes back. Two names for one member is a
   typo, not a declaration. *)
let delta_reasoning_format_of_fields fields =
  match String.split_on_char reasoning_streaming_field_separator fields with
  | [ field ] -> Option.map (fun field -> Delta_reasoning_field field) (delta_member_name field)
  | [ replayed; also_read ] ->
    (match delta_member_name replayed, delta_member_name also_read with
     | Some replayed, Some also_read when not (String.equal replayed also_read) ->
       Some (Delta_reasoning_field_either { replayed; also_read })
     | Some _, Some _ | None, _ | _, None -> None)
  | [] | _ :: _ :: _ :: _ -> None
;;

let reasoning_streaming_format_of_string raw =
  match normalize raw with
  | "" | "default" -> Some Default_reasoning_streaming
  | "none" -> Some No_reasoning_streaming
  | "template_parser" -> Some Template_reasoning_streaming
  | normalized
    when String.starts_with
           ~prefix:reasoning_streaming_delta_details_prefix
           normalized ->
    fields_after_prefix ~prefix:reasoning_streaming_delta_details_prefix normalized
    |> delta_member_name
    |> Option.map (fun field -> Delta_reasoning_field_and_details field)
  | normalized when String.starts_with ~prefix:reasoning_streaming_delta_prefix normalized
    ->
    fields_after_prefix ~prefix:reasoning_streaming_delta_prefix normalized
    |> delta_reasoning_format_of_fields
  | _ -> None
;;

let sampling_parameter_table =
  [ "temperature", Temperature
  ; "top_p", Top_p
  ; "top_k", Top_k
  ; "min_p", Min_p
  ; "presence_penalty", Presence_penalty
  ; "frequency_penalty", Frequency_penalty
  ; "seed", Seed
  ]
;;

let sampling_parameter_values = List.map fst sampling_parameter_table

let sampling_parameter_of_string raw =
  match normalize raw with
  | "" -> None
  | normalized -> List.assoc_opt normalized sampling_parameter_table
;;

let sampling_parameter_to_string = function
  | Temperature -> "temperature"
  | Top_p -> "top_p"
  | Top_k -> "top_k"
  | Min_p -> "min_p"
  | Presence_penalty -> "presence_penalty"
  | Frequency_penalty -> "frequency_penalty"
  | Seed -> "seed"
;;

let%test "sampling_parameter values parse through the canonical table" =
  List.for_all
    (fun raw -> Option.is_some (sampling_parameter_of_string raw))
    sampling_parameter_values
;;

let%test "sampling_parameter round-trips through to_string and of_string" =
  List.for_all
    (fun (_raw, parameter) ->
       sampling_parameter_of_string (sampling_parameter_to_string parameter)
       = Some parameter)
    sampling_parameter_table
;;

(* Model-row bases accept only concrete presets. Provider declarations decode
   their explicit models-only choice separately. Each preset has the one
   spelling {!Capability_preset.to_string} gives it. *)
let base_label_values = Capability_preset.labels
;;

let json_schema_dialect_values = [ "openai_json_schema"; "json_object_schema" ]

let json_schema_dialect_of_string = function
  | "openai_json_schema" -> Some Openai_json_schema
  | "json_object_schema" -> Some Json_object_schema
  | _ -> None
;;

let json_schema_dialect_to_string = function
  | Openai_json_schema -> "openai_json_schema"
  | Json_object_schema -> "json_object_schema"
;;

let cache_session_wire_table =
  [ "none", No_cache_session_wire
  ; "openrouter_session_id", Openrouter_session_id
  ; "prompt_cache_key", Prompt_cache_key
  ]
;;

let cache_session_wire_values = List.map fst cache_session_wire_table

let cache_session_wire_of_string raw =
  match normalize raw with
  | "" -> None
  | normalized -> List.assoc_opt normalized cache_session_wire_table
;;

let cache_session_wire_to_string = function
  | No_cache_session_wire -> "none"
  | Openrouter_session_id -> "openrouter_session_id"
  | Prompt_cache_key -> "prompt_cache_key"
;;

let%test "cache_session_wire round-trips through to_string and of_string" =
  List.for_all
    (fun (_raw, wire) ->
       cache_session_wire_of_string (cache_session_wire_to_string wire) = Some wire)
    cache_session_wire_table
;;

let prompt_cache_wire_table =
  [ "none", No_prompt_cache_wire
  ; "openrouter_top_level_cache_control", Openrouter_top_level_cache_control
  ; "kimi_prompt_cache_options", Kimi_prompt_cache_options
  ; "gemini_explicit_cached_content", Gemini_explicit_cached_content
  ]
;;

let prompt_cache_wire_values = List.map fst prompt_cache_wire_table

let prompt_cache_wire_of_string raw =
  match normalize raw with
  | "" -> None
  | normalized -> List.assoc_opt normalized prompt_cache_wire_table
;;

let prompt_cache_wire_to_string = function
  | No_prompt_cache_wire -> "none"
  | Openrouter_top_level_cache_control -> "openrouter_top_level_cache_control"
  | Kimi_prompt_cache_options -> "kimi_prompt_cache_options"
  | Gemini_explicit_cached_content -> "gemini_explicit_cached_content"
;;

let%test "prompt_cache_wire round-trips through to_string and of_string" =
  List.for_all
    (fun (_raw, wire) ->
       prompt_cache_wire_of_string (prompt_cache_wire_to_string wire) = Some wire)
    prompt_cache_wire_table
;;

let cache_retention_table =
  [ "5m", Five_minutes
  ; "1h", One_hour
  ; "in_memory", In_memory
  ; "24h", Twenty_four_hours
  ]
;;

let cache_retention_values = List.map fst cache_retention_table
let cache_retention_of_string raw = List.assoc_opt raw cache_retention_table

let cache_retention_to_string = function
  | Five_minutes -> "5m"
  | One_hour -> "1h"
  | In_memory -> "in_memory"
  | Twenty_four_hours -> "24h"
;;

let%test "cache_retention round-trips through to_string and of_string" =
  List.for_all
    (fun (_raw, retention) ->
       cache_retention_of_string (cache_retention_to_string retention) = Some retention)
    cache_retention_table
;;

let media_carrier_table =
  [ "inline_base64", Inline_base64
  ; "remote_url", Remote_url
  ; "provider_file_id", Provider_file_id
  ; "provider_file_uri", Provider_file_uri
  ]
;;

let media_carrier_of_string raw =
  match normalize raw with
  | "" -> None
  | normalized -> List.assoc_opt normalized media_carrier_table
;;

let media_carrier_to_string = function
  | Inline_base64 -> "inline_base64"
  | Remote_url -> "remote_url"
  | Provider_file_id -> "provider_file_id"
  | Provider_file_uri -> "provider_file_uri"
;;

let tool_result_media_mode_table =
  [ "unsupported", Tool_media_unsupported
  ; "inline_in_tool_result", Inline_in_tool_result
  ; "native_function_response_parts", Native_function_response_parts
  ; "hoisted_user_followup", Hoisted_user_followup
  ]
;;

let tool_result_media_mode_of_string raw =
  match normalize raw with
  | "" -> None
  | normalized -> List.assoc_opt normalized tool_result_media_mode_table
;;

let tool_result_media_mode_to_string = function
  | Tool_media_unsupported -> "unsupported"
  | Inline_in_tool_result -> "inline_in_tool_result"
  | Native_function_response_parts -> "native_function_response_parts"
  | Hoisted_user_followup -> "hoisted_user_followup"
;;

let images_api_dialect_table =
  [ "openai_images_v1", Openai_images_v1
  ; "zai_images_v4", Zai_images_v4
  ; "xai_images_v1", Xai_images_v1
  ; "gemini_imagen_predict", Gemini_imagen_predict
  ]
;;

let images_api_dialect_of_string raw =
  match normalize raw with
  | "" -> None
  | normalized -> List.assoc_opt normalized images_api_dialect_table
;;

let images_api_dialect_to_string = function
  | Openai_images_v1 -> "openai_images_v1"
  | Zai_images_v4 -> "zai_images_v4"
  | Xai_images_v1 -> "xai_images_v1"
  | Gemini_imagen_predict -> "gemini_imagen_predict"
;;

let image_output_contract_table =
  [ "none", No_image_output
  ; "in_turn_gemini_modalities", In_turn_gemini_modalities
  ; "in_turn_openai_responses_tool", In_turn_openai_responses_tool
  ; "in_turn_openai_chat_modalities", In_turn_openai_chat_modalities
  ; "in_turn_codex_item", In_turn_codex_item
  ; "in_turn_acp_chunk", In_turn_acp_chunk
  ; "openai_images_v1", Endpoint_images_api Openai_images_v1
  ; "zai_images_v4", Endpoint_images_api Zai_images_v4
  ; "xai_images_v1", Endpoint_images_api Xai_images_v1
  ; "gemini_imagen_predict", Endpoint_images_api Gemini_imagen_predict
  ]
;;

let image_output_contract_values = List.map fst image_output_contract_table

let image_output_contract_of_string raw =
  match normalize raw with
  | "" -> None
  | normalized -> List.assoc_opt normalized image_output_contract_table
;;

let image_output_contract_to_string = function
  | No_image_output -> "none"
  | In_turn_gemini_modalities -> "in_turn_gemini_modalities"
  | In_turn_openai_responses_tool -> "in_turn_openai_responses_tool"
  | In_turn_openai_chat_modalities -> "in_turn_openai_chat_modalities"
  | In_turn_codex_item -> "in_turn_codex_item"
  | In_turn_acp_chunk -> "in_turn_acp_chunk"
  | Endpoint_images_api dialect -> images_api_dialect_to_string dialect
;;

let%test "media_carrier round-trips through to_string and of_string" =
  List.for_all
    (fun (_raw, carrier) ->
       media_carrier_of_string (media_carrier_to_string carrier) = Some carrier)
    media_carrier_table
;;

let%test "tool_result_media_mode round-trips through to_string and of_string" =
  List.for_all
    (fun (_raw, mode) ->
       tool_result_media_mode_of_string (tool_result_media_mode_to_string mode) = Some mode)
    tool_result_media_mode_table
;;

let%test "image_output_contract round-trips through to_string and of_string" =
  List.for_all
    (fun (_raw, contract) ->
       image_output_contract_of_string (image_output_contract_to_string contract) = Some contract)
    image_output_contract_table
;;
