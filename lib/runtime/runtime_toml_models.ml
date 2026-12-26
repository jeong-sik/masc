open Runtime_toml_base
open Runtime_toml_providers

(* --- Layer 2: Models --- *)

let thinking_control_format_key = "thinking-control-format"
let accepted_reasoning_efforts_key = "accepted-reasoning-efforts"
let anthropic_thinking_control_key = "anthropic-thinking-control"
let thinking_control_token_key = "thinking-control-token"

let exact_non_empty_string_opt_field ~(path : string) (tbl : Otoml.t) (key : string)
  : (string option, parse_error list) result
  =
  match typed_find "a string" path tbl key Otoml.get_string with
  | Error _ as error -> error
  | Ok None -> Ok None
  | Ok (Some value) when String.trim value = "" ->
    Error (error (path ^ "." ^ key) (key ^ " must be non-empty"))
  | Ok (Some value) when value <> String.trim value ->
    Error (error (path ^ "." ^ key) (key ^ " must not have leading or trailing whitespace"))
  | Ok (Some value) -> Ok (Some value)
;;

let hyphenated = String.map (function '_' -> '-' | c -> c)

let thinking_control_format_name format =
  hyphenated (Llm_provider.Capability_vocab.canonical_label_of_thinking_control_format format)
;;

let parse_thinking_control_format ~(path : string) ~(token : string option) (raw : string)
  : (Runtime_schema.thinking_control_format, parse_error list) result
  =
  (* Normalize TOML kebab-case spellings into the single canonical vocabulary
     owned by [Llm_provider.Capability_vocab], which validates both the format
     label and companion [thinking-control-token]. *)
  let normalized =
    String.lowercase_ascii (String.trim raw)
    |> String.map (function '-' -> '_' | c -> c)
  in
  let label =
    match normalized with
    | "" -> "none"
    | other -> other
  in
  match Llm_provider.Capability_vocab.decode_thinking_control_format { label; token } with
  | Ok format -> Ok format
  | Error (Llm_provider.Capability_vocab.Unknown_label _) ->
    let names =
      List.map hyphenated Llm_provider.Capability_vocab.thinking_control_format_values
    in
    Error
      (error
         (path ^ ".thinking-control-format")
         (Printf.sprintf
            "unknown thinking-control-format %S — expected one of %s"
            raw
            (String.concat "|" names)))
  | Error Llm_provider.Capability_vocab.Token_required ->
    Error
      (error
         (path ^ ".thinking-control-format")
         "chat-template-token requires a thinking-control-token key \
          naming the template token (e.g. \"<|think|>\")")
  | Error Llm_provider.Capability_vocab.Token_forbidden ->
    Error
      (error
         (path ^ "." ^ thinking_control_token_key)
         (Printf.sprintf
            "thinking-control-token is only valid with \
             thinking-control-format = \"chat-template-token\" (got %S)"
            raw))
  | Error (Llm_provider.Capability_vocab.Invalid_token _) ->
    Error
      (error
         (path ^ "." ^ thinking_control_token_key)
         "thinking-control-token must be a non-empty string without \
          leading or trailing whitespace")
;;

let supports_image_input_key = "supports-image-input"
let supports_image_output_key = "supports-image-output"

let parse_model_capabilities ~(path : string) (tbl : Otoml.t)
  : (Runtime_schema.model_capabilities, parse_error list) result
  =
  let keys =
    [ Runtime_number_key.(name Max_output_tokens)
    ; thinking_control_format_key
    ; thinking_control_token_key
    ; anthropic_thinking_control_key
    ; accepted_reasoning_efforts_key
    ; "reasoning-streaming-format"
    ; "supports-tool-choice"
    ; "supports-required-tool-choice"
    ; "supports-named-tool-choice"
    ; "supports-parallel-tool-calls"
    ; supports_image_input_key
    ; supports_image_output_key
    ; "supports-document-input"
    ; "supports-audio-input"
    ; "supports-video-input"
    ; "supports-multimodal-inputs"
    ; "supports-response-format-json"
    ; "supports-structured-output"
    ; "supports-system-prompt"
    ; "supports-assistant-prefill"
    ; "supports-prompt-caching"
    ; "supports-top-k"
    ; "supports-min-p"
    ; "supports-seed"
    ; "emits-usage-tokens"
    ]
  in
  let unknown_key_errors =
    match tbl with
    | Otoml.TomlTable entries | Otoml.TomlInlineTable entries ->
      List.concat_map
        (fun (key, _) ->
           if List.mem key keys
           then []
           else
             error
               (path ^ "." ^ key)
               (Printf.sprintf
                  "unknown model capabilities key %S; expected %s"
                  key
                  (String.concat ", " keys)))
        entries
    | Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _
    | Otoml.TomlBoolean _ | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _
    | Otoml.TomlLocalDate _ | Otoml.TomlLocalTime _ | Otoml.TomlArray _
    | Otoml.TomlTableArray _ -> error path "capabilities must be a TOML table"
  in
  let open Result.Syntax in
  let* () =
    match unknown_key_errors with
    | [] -> Ok ()
    | errors -> Error errors
  in
  (* Exact TOML presence: [None] is "the operator wrote nothing here", which
     each consumer resolves against the layer it owns. A [false] default here
     made an unwritten key indistinguishable from a written [false] (#37435). *)
  let b key = typed_find "a boolean" path tbl key Otoml.get_boolean in
  let reasoning_streaming_format_result =
    match typed_find "a string" path tbl "reasoning-streaming-format" Otoml.get_string with
    | Error errors -> Error errors
    | Ok None -> Ok None
    | Ok (Some raw) ->
      (match Llm_provider.Capability_vocab.reasoning_streaming_format_of_string raw with
       | Some format -> Ok (Some format)
       | None ->
         Error
           (error
              (path ^ ".reasoning-streaming-format")
              (Printf.sprintf
                 "unknown reasoning-streaming-format %S — expected %s"
                 raw
                 Llm_provider.Capability_vocab.reasoning_streaming_format_syntax)))
  in
  let anthropic_thinking_control_result =
    match typed_find "a string" path tbl anthropic_thinking_control_key Otoml.get_string with
    | Error errors -> Error errors
    | Ok None -> Ok None
    | Ok (Some raw) ->
      (* Both spellings, like the sibling thinking-control-format: the catalog
         vocabulary is underscore-joined, the dashboard projection is
         hyphen-joined, and either must round-trip through this parser. *)
      let normalized = String.map (fun c -> if Char.equal c '-' then '_' else c) raw in
      (match Llm_provider.Capability_vocab.anthropic_thinking_control_of_string normalized with
       | Some policy ->
         Ok (Some (Llm_provider.Capabilities.anthropic_thinking_control_of_vocab_value policy))
       | None ->
         Error
           (error
              (path ^ "." ^ anthropic_thinking_control_key)
              (Printf.sprintf
                 "unknown %s %S — expected %s"
                 anthropic_thinking_control_key
                 raw
                 (String.concat
                    "|"
                    Llm_provider.Capability_vocab.anthropic_thinking_control_values))))
  in
  let positive_int_opt_field key =
    match typed_find "an integer" path tbl key Otoml.get_integer with
    | Error _ as error -> error
    | Ok None -> Ok None
    | Ok (Some n) when n > 0 -> Ok (Some n)
    | Ok (Some n) ->
      Log.Runtime.warn "runtime_toml: %s.capabilities.%s = %d — expected positive integer, ignoring"
          path
          key
          n;
      Ok None
  in
  let thinking_control_format_result =
    match
      ( typed_find "a string" path tbl thinking_control_format_key Otoml.get_string
      , exact_non_empty_string_opt_field ~path tbl thinking_control_token_key )
    with
    | Error errs, _ | _, Error errs -> Error errs
    | Ok None, Ok token ->
      (match token with
       | None -> Ok Runtime_schema.No_thinking_control
       | Some _ ->
         Error
           (error
              (path ^ "." ^ thinking_control_token_key)
              "thinking-control-token requires thinking-control-format = \
               \"chat-template-token\""))
    | Ok (Some raw), Ok token -> parse_thinking_control_format ~path ~token raw
  in
  (* The efforts a categorical reasoning-effort wire accepts from this model,
     probed against the operator's own endpoint. The dispatch check refuses
     an effort until some layer declares this list, and the catalog cannot
     know an operator's gateway: without this key the refusal has no
     operator-side answer (2026-11-04, opencode_go deepseek-v4.1-flash). *)
  let accepted_reasoning_efforts_result =
    match Otoml.find_opt tbl Fun.id [ accepted_reasoning_efforts_key ] with
    | None -> Ok None
    | Some (Otoml.TomlArray entries) ->
      let efforts, errs =
        List.fold_left
          (fun (efforts, errs) entry ->
             match entry with
             | Otoml.TomlString value ->
               (match Llm_provider.Reasoning_effort.of_string value with
                | Some effort -> efforts @ [ effort ], errs
                | None ->
                  ( efforts
                  , errs
                    @ error
                        (path ^ ".accepted-reasoning-efforts")
                        (Printf.sprintf
                           "unknown reasoning effort %S — expected one of %s"
                           value
                           (String.concat
                              ", "
                              Llm_provider.Reasoning_effort.all_wire_values)) ))
             | Otoml.TomlInteger _ | Otoml.TomlFloat _ | Otoml.TomlBoolean _
             | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _
             | Otoml.TomlLocalDate _ | Otoml.TomlLocalTime _
             | Otoml.TomlArray _ | Otoml.TomlTable _ | Otoml.TomlInlineTable _
             | Otoml.TomlTableArray _ ->
               ( efforts
               , errs
                 @ error
                     (path ^ ".accepted-reasoning-efforts")
                     "accepted-reasoning-efforts entries must be strings" ))
          ([], [])
          entries
      in
      (match efforts, errs with
       | [], [] -> Ok None
       | efforts, [] -> Ok (Some efforts)
       | _, errs -> Error errs)
    | Some (Otoml.TomlString _) | Some (Otoml.TomlInteger _) | Some (Otoml.TomlFloat _)
    | Some (Otoml.TomlBoolean _) | Some (Otoml.TomlOffsetDateTime _)
    | Some (Otoml.TomlLocalDateTime _) | Some (Otoml.TomlLocalDate _)
    | Some (Otoml.TomlLocalTime _) | Some (Otoml.TomlTable _)
    | Some (Otoml.TomlInlineTable _) | Some (Otoml.TomlTableArray _) ->
      Error (error (path ^ ".accepted-reasoning-efforts") "accepted-reasoning-efforts must be an array of strings")
  in
  let* thinking_control_format = thinking_control_format_result in
  let* reasoning_streaming_format = reasoning_streaming_format_result in
  let* anthropic_thinking_control = anthropic_thinking_control_result in
  let* accepted_reasoning_efforts = accepted_reasoning_efforts_result in
  let* max_output_tokens = positive_int_opt_field Runtime_number_key.(name Max_output_tokens) in
  let* supports_tool_choice = b "supports-tool-choice" in
  let* supports_required_tool_choice = b "supports-required-tool-choice" in
  let* supports_named_tool_choice = b "supports-named-tool-choice" in
  let* supports_parallel_tool_calls = b "supports-parallel-tool-calls" in
  let* supports_image_input = b supports_image_input_key in
  let* supports_image_output = b supports_image_output_key in
  let* supports_document_input = b "supports-document-input" in
  let* supports_audio_input = b "supports-audio-input" in
  let* supports_video_input = b "supports-video-input" in
  let* supports_multimodal_inputs = b "supports-multimodal-inputs" in
  let* supports_response_format_json = b "supports-response-format-json" in
  let* supports_structured_output = b "supports-structured-output" in
  let* supports_system_prompt = b "supports-system-prompt" in
  let* supports_assistant_prefill = b "supports-assistant-prefill" in
  let* supports_prompt_caching = b "supports-prompt-caching" in
  let* supports_top_k = b "supports-top-k" in
  let* supports_min_p = b "supports-min-p" in
  let* supports_seed = b "supports-seed" in
  let* emits_usage_tokens = b "emits-usage-tokens" in
  Ok
    { Runtime_schema.max_output_tokens
    ; supports_tool_choice
    ; supports_required_tool_choice
    ; supports_named_tool_choice
    ; supports_parallel_tool_calls
    ; thinking_control_format
    ; declared_thinking_control_format =
        (match Otoml.find_opt tbl Fun.id [ thinking_control_format_key ] with
         | None -> None
         | Some _ -> Some thinking_control_format)
    ; accepted_reasoning_efforts
    ; anthropic_thinking_control
    ; reasoning_streaming_format
    ; supports_image_input
    ; supports_image_output
    ; supports_document_input
    ; supports_audio_input
    ; supports_video_input
    ; supports_multimodal_inputs
    ; supports_response_format_json
    ; supports_structured_output
    ; supports_system_prompt
    ; supports_assistant_prefill
    ; supports_prompt_caching
    ; supports_top_k
    ; supports_min_p
    ; supports_seed
    ; emits_usage_tokens
    }
;;

let number_opt_field ~(path : string) ~(key : string) (tbl : Otoml.t)
  : (float option, parse_error list) result
  =
  match Otoml.find_opt tbl Fun.id [ key ] with
  | None -> Ok None
  | Some value ->
    let as_float =
      match value with
      | Otoml.TomlFloat v -> Some v
      | Otoml.TomlInteger v -> Some (float_of_int v)
      | Otoml.TomlString _ | Otoml.TomlBoolean _ | Otoml.TomlOffsetDateTime _
      | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _ | Otoml.TomlLocalTime _
      | Otoml.TomlArray _ | Otoml.TomlTable _ | Otoml.TomlInlineTable _ | Otoml.TomlTableArray _ -> None
    in
    (match as_float with
     | None -> Error (error (path ^ "." ^ key) (key ^ " must be a number"))
     | Some value -> Ok (Some value))
;;

let bounded_number_opt_field
      ~(path : string)
      ~(key : string)
      ~(lower : float)
      ~(upper : float)
      (tbl : Otoml.t)
  : (float option, parse_error list) result
  =
  match number_opt_field ~path ~key tbl with
  | Error _ as error -> error
  | Ok None -> Ok None
  | Ok (Some value) when Float.is_finite value && value >= lower && value <= upper ->
    Ok (Some value)
  | Ok (Some value) ->
    Error
      (error
         (path ^ "." ^ key)
         (Printf.sprintf
            "%s must be a finite number in [%g, %g]; got %g"
            key
            lower
            upper
            value))
;;

(* Read the optional per-model [temperature]. A TOML integer (1) or float (1.0)
   both read as a float so an operator is not tripped by "1 vs 1.0". Absent →
   [Ok None] (caller keeps its fallback). Wrong type or out of
   {!Runtime_number_key.temperature_range} → parse error: reject at load rather than
   send an out-of-range value the provider would reject at request time. *)
let temperature_opt_field ~(path : string) (tbl : Otoml.t)
  : (float option, parse_error list) result
  =
  bounded_number_opt_field
    ~path
    ~key:Runtime_number_key.(name Temperature)
    ~lower:Runtime_number_key.temperature_range.lowest
    ~upper:Runtime_number_key.temperature_range.highest
    tbl
;;

let probability_opt_field ~(path : string) ~(key : string) (tbl : Otoml.t)
  : (float option, parse_error list) result
  =
  bounded_number_opt_field
    ~path
    ~key
    ~lower:Runtime_number_key.probability_range.lowest
    ~upper:Runtime_number_key.probability_range.highest
    tbl
;;

(* Per-model context-growth thresholds (masc#54868). These used to be code
   constants ([rollover 0.80], [tail quantum], [keep newest quarter]);
   the operator now declares them per model. Absent keeps the consumer
   fallback (the same values), so an older file loads unchanged. *)
let context_rollover_threshold_opt_field ~(path : string) (tbl : Otoml.t)
  : (float option, parse_error list) result
  =
  match
    bounded_number_opt_field
      ~path
      ~key:Runtime_number_key.(name Context_rollover_threshold)
      ~lower:0.0
      ~upper:1.0
      tbl
  with
  | Ok (Some value) when value <= 0.0 ->
    Error
      (error
         (path ^ "." ^ Runtime_number_key.(name Context_rollover_threshold))
         (Printf.sprintf
            "context-rollover-threshold must be in (0.0, 1.0]; got %g"
            value))
  | Ok (Some _ as value) -> Ok value
  | Ok None -> Ok None
  | Error _ as err -> err
;;

(* The point at which an ACP host compacts its own session during a turn, as
   a fraction of the lane's limit. A host that reached the limit has nothing
   left to compact into, and Muse Code takes the value as a soft fraction that
   must stay below its hard fraction of 1.0, so both ends are open. *)
let agent_compaction_threshold_opt_field ~(path : string) (tbl : Otoml.t)
  : (float option, parse_error list) result
  =
  let key = Runtime_number_key.(name Agent_compaction_threshold) in
  match number_opt_field ~path ~key tbl with
  | Error _ as error -> error
  | Ok None -> Ok None
  | Ok (Some value) when Float.is_finite value && value > 0.0 && value < 1.0 ->
    Ok (Some value)
  | Ok (Some value) ->
    Error
      (error
         (path ^ "." ^ key)
         (Printf.sprintf "%s must be a finite number in (0, 1); got %g" key value))
;;

let speed_key = "speed"

let speed_opt_field ~(path : string) (tbl : Otoml.t)
  : (Runtime_speed.t option, parse_error list) result
  =
  match typed_find "a string" path tbl speed_key Otoml.get_string with
  | Error errors -> Error errors
  | Ok None -> Ok None
  | Ok (Some raw) ->
    (match Runtime_speed.of_string raw with
     | Some _ as speed -> Ok speed
     | None ->
       Error
         (error
            (path ^ "." ^ speed_key)
            (Printf.sprintf
               "%s must be one of %s; got %S"
               speed_key
               (String.concat ", " (List.map Runtime_speed.to_string Runtime_speed.all))
               raw)))
;;

let compaction_keep_ratio_opt_field ~(path : string) (tbl : Otoml.t)
  : (float option, parse_error list) result
  =
  match
    bounded_number_opt_field
      ~path
      ~key:Runtime_number_key.(name Compaction_keep_ratio)
      ~lower:0.0
      ~upper:1.0
      tbl
  with
  | Ok (Some value) when value >= 1.0 ->
    Error
      (error
         (path ^ "." ^ Runtime_number_key.(name Compaction_keep_ratio))
         (Printf.sprintf
            "compaction-keep-ratio must be in [0.0, 1.0); got %g"
            value))
  | Ok (Some _ as value) -> Ok value
  | Ok None -> Ok None
  | Error _ as err -> err
;;

let sampling_capability_errors
      ~(path : string)
      ~(described_at : string)
      ~(capabilities : Runtime_schema.model_capabilities option)
      ~(top_k : int option)
      ~(min_p : float option)
  : parse_error list
  =
  match capabilities with
  | None -> []
  | Some capabilities ->
    (* A declaration-layer question: did the operator authorize this sampling
       field for this model? Not declared is not authorized, exactly as before
       #37435 — the wire's preset does not answer it, because the operator is
       the one asserting the model accepts the field. *)
    let sampling_error ~key ~declared =
      match declared with
      | Some true -> []
      | Some false ->
        error
          (path ^ "." ^ key)
          (Printf.sprintf "%s is set but %s.capabilities.supports-%s is false" key described_at key)
      | None ->
        error
          (path ^ "." ^ key)
          (Printf.sprintf
             "%s is set but %s.capabilities.supports-%s is not declared"
             key
             described_at
             key)
    in
    let top_k_errors =
      match top_k with
      | Some _ ->
        sampling_error
          ~key:Runtime_number_key.(name Top_k)
          ~declared:capabilities.supports_top_k
      | None -> []
    in
    let min_p_errors =
      match min_p with
      | Some _ ->
        sampling_error
          ~key:Runtime_number_key.(name Min_p)
          ~declared:capabilities.supports_min_p
      | None -> []
    in
    top_k_errors @ min_p_errors
;;

(* What a file states of a model, or a step of what its model is sent. The caller
   hands over the keys it lets its table state. *)
let parse_model_row ~(path : string) (id : string) (tbl : Otoml.t)
  : (Runtime_schema.model_spec, parse_error list) result
  =
  let max_context_result =
    positive_int_opt_field ~path ~key:Runtime_number_key.(name Max_context) tbl
  in
  (
    let tools_support_result =
      typed_find_or "a boolean" path tbl "tools-support" Otoml.get_boolean ~default:false
    in
    let thinking_support_result =
      typed_find "a boolean" path tbl "thinking-support" Otoml.get_boolean
    in
    let preserve_thinking_result =
      typed_find "a boolean" path tbl "preserve-thinking" Otoml.get_boolean
    in
    let streaming_result =
      typed_find_or "a boolean" path tbl "streaming" Otoml.get_boolean ~default:true
    in
    let capabilities_result =
      match Otoml.find_opt tbl Fun.id [ Runtime_number_key.capabilities_table ] with
      | None -> Ok None
      | Some t ->
        Result.map Option.some (parse_model_capabilities
             ~path:(path ^ "." ^ Runtime_number_key.capabilities_table)
             t)
    in
    let temperature_result = temperature_opt_field ~path tbl in
    let top_p_result = probability_opt_field ~path ~key:Runtime_number_key.(name Top_p) tbl in
    let top_k_result = positive_int_opt_field ~path ~key:Runtime_number_key.(name Top_k) tbl in
    let min_p_result = probability_opt_field ~path ~key:Runtime_number_key.(name Min_p) tbl in
    let context_rollover_result = context_rollover_threshold_opt_field ~path tbl in
    let tail_window_result =
      positive_int_opt_field ~path ~key:Runtime_number_key.(name Tail_window_messages) tbl
    in
    let keep_ratio_result = compaction_keep_ratio_opt_field ~path tbl in
    let agent_compaction_result = agent_compaction_threshold_opt_field ~path tbl in
    let speed_result = speed_opt_field ~path tbl in
    let explicit_context_cache_ttl_s_result =
      positive_int_opt_field
        ~path
        ~key:Runtime_schema.explicit_context_cache_ttl_s_key
        tbl
    in
    let open Result.Syntax in
    let* tools_support = tools_support_result in
    let* thinking_support = thinking_support_result in
    let* preserve_thinking = preserve_thinking_result in
    let* streaming = streaming_result in
    let* max_context = max_context_result in
    let* capabilities = capabilities_result in
    let* temperature = temperature_result in
    let* top_p = top_p_result in
    let* top_k = top_k_result in
    let* min_p = min_p_result in
    let* context_rollover_threshold = context_rollover_result in
    let* tail_window_messages = tail_window_result in
    let* compaction_keep_ratio = keep_ratio_result in
    let* agent_compaction_threshold = agent_compaction_result in
    let* speed = speed_result in
    let* explicit_context_cache_ttl_s = explicit_context_cache_ttl_s_result in
    Ok
      { Runtime_schema.id
      ; api_name = id
      ; tools_support
      ; max_context
      ; thinking_support
      ; preserve_thinking
      ; streaming
      ; temperature
      ; top_p
      ; top_k
      ; min_p
      ; reasoning_effort = None
      ; thinking_control = As_supported
      ; context_rollover_threshold
      ; tail_window_messages
      ; compaction_keep_ratio
      ; agent_compaction_threshold
      ; speed
      ; explicit_context_cache_ttl_s
      ; capabilities
      })
;;
