type t =
  | Anthropic_messages
  | Openai_chat
  | Openai_responses
  | Ollama_chat
  | Gemini_generate_content
  | Glm_chat

let anthropic_messages = Anthropic_messages
let openai_chat = Openai_chat
let openai_responses = Openai_responses
let ollama_chat = Ollama_chat
let gemini_generate_content = Gemini_generate_content

let output_token_envelope = function
  | Anthropic_messages -> Types.Anthropic_messages_max_tokens
  | Openai_chat | Glm_chat -> Types.Openai_chat_max_tokens
  | Openai_responses -> Types.Openai_responses_max_output_tokens
  | Ollama_chat -> Types.Ollama_options_num_predict
  | Gemini_generate_content -> Types.Gemini_generation_config_max_output_tokens
;;

type json_schema_wire =
  | Raw_schema
  | Openai_named_schema

let fingerprint_tag = function
  | Anthropic_messages -> "anthropic-messages"
  | Openai_chat -> "openai-chat"
  | Openai_responses -> "openai-responses"
  | Ollama_chat -> "ollama-chat"
  | Gemini_generate_content -> "gemini-generate-content"
  | Glm_chat -> "glm-chat"
;;

let json_schema_wire ?(chat_dialect = Capabilities.Openai_json_schema) = function
  | Openai_chat ->
    (match chat_dialect with
     | Capabilities.Openai_json_schema -> Openai_named_schema
     | Capabilities.Json_object_schema -> Raw_schema)
  | Openai_responses | Glm_chat -> Openai_named_schema
  | Anthropic_messages | Ollama_chat | Gemini_generate_content -> Raw_schema
;;

let supports_json_mode = function
  | Openai_chat | Openai_responses | Ollama_chat | Gemini_generate_content | Glm_chat ->
    true
  | Anthropic_messages -> false
;;

let of_config (config : Provider_config.t) =
  (* [kind] owns the wire contract. In particular, Kimi remains Anthropic
     Messages through custom proxy paths; callers targeting Kimi's OpenAI-
     compatible endpoint must declare [OpenAI_compat]. The only path-selected
     sub-protocol is the validated OpenAI Responses endpoint. *)
  match config.kind with
  | Provider_config.Anthropic | Provider_config.Kimi -> Anthropic_messages
  | Provider_config.OpenAI_compat
    when Provider_config.request_path_targets_responses_api config.request_path ->
    Openai_responses
  | Provider_config.OpenAI_compat -> Openai_chat
  | Provider_config.Ollama -> Ollama_chat
  | Provider_config.Gemini -> Gemini_generate_content
  | Provider_config.Glm -> Glm_chat
;;

let%test "kind owns codec; path and model strings do not infer it" =
  let codec ?request_path ~kind ~model_id () =
    Provider_config.make ?request_path ~kind ~model_id ~base_url:"https://example.test" ()
    |> of_config
  in
  let cases =
    [ ( codec ~kind:Provider_config.Anthropic ~model_id:"model" ()
      , Anthropic_messages
      , false
      , Raw_schema )
    ; ( codec
          ~request_path:"/v1/chat/completions"
          ~kind:Provider_config.Kimi
          ~model_id:"kimi-for-coding"
          ()
      , Anthropic_messages
      , false
      , Raw_schema )
    ; ( codec ~kind:Provider_config.OpenAI_compat ~model_id:"kimi-for-coding" ()
      , Openai_chat
      , true
      , Openai_named_schema )
    ; ( codec
          ~request_path:"/v1/responses"
          ~kind:Provider_config.OpenAI_compat
          ~model_id:"model"
          ()
      , Openai_responses
      , true
      , Openai_named_schema )
    ; ( codec ~kind:Provider_config.Ollama ~model_id:"model" ()
      , Ollama_chat
      , true
      , Raw_schema )
    ; ( codec ~kind:Provider_config.Gemini ~model_id:"model" ()
      , Gemini_generate_content
      , true
      , Raw_schema )
    ; ( codec ~kind:Provider_config.Glm ~model_id:"model" ()
      , Glm_chat
      , true
      , Openai_named_schema )
    ]
  in
  List.for_all
    (fun (actual, expected, json_mode, schema_wire) ->
       actual = expected
       && Bool.equal (supports_json_mode actual) json_mode
       && json_schema_wire actual = schema_wire)
    cases
;;

module Token_usage = struct
  type 'a field = Absent | Invalid | Reported of 'a

  type observation =
    { input : int field
    ; output : int field
    ; reasoning : int field
    }

  let empty = { input = Absent; output = Absent; reasoning = Absent }
  let invalid = { input = Invalid; output = Invalid; reasoning = Invalid }

  (* A duplicate key is ambiguous even when its two values agree. Distinct
     aliases may coexist when they report exactly the same count. *)
  let member key = function
    | `Assoc fields ->
      let rec loop found = function
        | [] -> found
        | (name, value) :: rest ->
          if String.equal name key then
            (match found with
             | Absent -> loop (Reported value) rest
             | Reported _ | Invalid -> Invalid)
          else loop found rest
      in
      loop Absent fields
    | _ -> Invalid
  ;;

  let count json name =
    match member name json with
    | Reported (`Int n) when n >= 0 -> Reported n
    | Absent -> Absent
    | Invalid | Reported _ -> Invalid
  ;;

  let aliases json first second =
    match count json first, count json second with
    | Absent, value | value, Absent -> value
    | Reported a, Reported b when a = b -> Reported a
    | Invalid, _ | _, Invalid | Reported _, Reported _ -> Invalid
  ;;

  let details json name =
    match member name json with
    | Absent -> Absent
    | Invalid -> Invalid
    | Reported fields -> count fields "reasoning_tokens"
  ;;

  let replace previous = function Absent -> previous | (Reported _ | Invalid) as n -> n

  let observe codec previous json =
    let envelope =
      match codec with
      | Openai_chat | Glm_chat ->
        (match json with `List (first :: _) -> first | _ -> json)
      | Anthropic_messages | Openai_responses | Ollama_chat | Gemini_generate_content -> json
    in
    let usage = match codec with
      | Gemini_generate_content -> member "usageMetadata" envelope
      | Ollama_chat -> Reported envelope
      | Openai_chat | Glm_chat | Anthropic_messages | Openai_responses ->
        member "usage" envelope
    in
    match usage with
    | Absent | Reported `Null -> previous
    | Invalid -> invalid
    | Reported fields ->
      (match codec with
       | Openai_chat | Glm_chat ->
         { input = replace previous.input (aliases fields "prompt_tokens" "input_tokens")
         ; output = replace previous.output (aliases fields "completion_tokens" "output_tokens")
         ; reasoning = replace previous.reasoning (details fields "completion_tokens_details")
         }
       | Anthropic_messages | Openai_responses ->
         { input = replace previous.input (count fields "input_tokens")
         ; output = replace previous.output (count fields "output_tokens")
         ; reasoning = replace previous.reasoning (details fields "output_tokens_details")
         }
       | Gemini_generate_content ->
         { input = replace previous.input (count fields "promptTokenCount")
         ; output = replace previous.output (count fields "candidatesTokenCount")
         ; reasoning = replace previous.reasoning (count fields "thoughtsTokenCount")
         }
       | Ollama_chat ->
         (* Each reading is a snapshot, including a cache-only one. *)
         { input = count fields "prompt_eval_count"
         ; output = count fields "eval_count"
         ; reasoning = Absent
         })
  ;;

  let attach codec observed (response : Types.api_response) =
    let measured field get =
      match field, response.usage with
      | Reported _, Some usage -> let n = get usage in if n >= 0 then Some n else None
      (* Ollama leaves the compatibility usage empty for an all-zero frame. *)
      | Reported 0, None when codec = Ollama_chat -> Some 0
      | (Invalid | Absent), _ | Reported _, None -> None
    in
    let reported_token_usage : Types.reported_token_usage =
      { reported_input_tokens = measured observed.input (fun u -> u.input_tokens)
      ; reported_output_tokens = measured observed.output (fun u -> u.output_tokens)
      }
    in
    let base = Option.value response.telemetry ~default:Types.default_inference_telemetry in
    let reasoning_tokens = match observed.reasoning with
      | Reported n -> Some n
      | Invalid | Absent -> None
    in
    { response with telemetry =
        Some { base with reported_token_usage = Some reported_token_usage; reasoning_tokens } }
  ;;

  let subtotal (response : Types.api_response) =
    match response.telemetry with
    | Some { reported_token_usage =
               Some { reported_input_tokens = Some input; reported_output_tokens = Some output }; _ } ->
      (match response.usage with
       | Some usage when usage.cache_creation_input_tokens >= 0 && usage.cache_read_input_tokens >= 0
                      && Option.fold ~none:true ~some:(fun cost -> Float.is_finite cost && cost >= 0.) usage.cost_usd ->
         Some usage
       | None when input = 0 && output = 0 -> Some Types.zero_api_usage
       | Some _ | None -> None)
    | Some _ | None -> None
  ;;
end

module Stream_model = struct
  type observation = Missing | Reported of string | Conflict

  let empty = Missing

  let observe current name =
    if String.trim name = "" then current
    else match current with
      | Missing -> Reported name
      | Reported prior when String.equal prior name -> current
      | Reported _ | Conflict -> Conflict
  ;;

  let observe_response current json =
    match Token_usage.member "model" json with
    | Reported (`String name) -> observe current name
    | Reported `Null | Absent -> current
    | Reported _ | Invalid -> Conflict
  ;;

  let attach codec observation (response : Types.api_response) =
    let set reported_model =
      let telemetry = Option.value response.telemetry ~default:Types.default_inference_telemetry in
      { response with telemetry = Some { telemetry with reported_model = Some reported_model } }
    in
    match observation, Types.reported_model_id response with
    | Missing, _ -> response
    | Reported name, Some prior when String.equal name prior -> response
    | Reported _, Some _ | Conflict, _ -> set Types.Conflicting_stream_models
    | Reported name, None ->
      (match codec with
       | Ollama_chat ->
         (* Ollama identifies the model on each NDJSON row. There is no
            message prelude to wait for, and no need to manufacture one. *)
         { (set (Types.Provider_reported_model name)) with model = name }
       | Openai_chat | Openai_responses | Glm_chat ->
         set (Types.Unpaired_stream_model name)
       | Gemini_generate_content | Anthropic_messages -> response)
  ;;
end
