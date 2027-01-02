(** Anthropic Claude API response parsing and request building.

    Pure functions operating on {!Llm_provider.Types}.
    {!build_request} uses {!Provider_config.t} (no agent_core coupling).
    The legacy [build_body_assoc] in agent_core delegates here. *)

open Types

type request_payload =
  { json : Yojson.Safe.t
  ; message_rows : Request_wire_observer.message_rows option
  }

type request_artifact = request_payload Request_artifact_internal.t

let request_json artifact = (Request_artifact_internal.payload artifact).json
let request_message_rows artifact = (Request_artifact_internal.payload artifact).message_rows
let request_payload artifact = Yojson.Safe.to_string (request_json artifact)
let request_output_token_receipt = Request_artifact_internal.output_token_receipt

let binding_controls_beta = "thinking-binding-controls-2026-08-01"
let turn_scoped_context_beta = "mid-conversation-system-clear-at-2026-08-21"

(* Measurement switch (RFC-AC-041 Q15, task-2306): set to a false value to stop
   sending [thinking.block_binding.prefix_mismatch_behavior = "drop_block"] on
   adaptive Sonnet/Haiku 5.5 completions. Read per request; the default keeps
   the current behaviour. *)
let drop_block_env_var = "AGENT_CORE_ANTHROPIC_DROP_BLOCK"

let request_headers ~body headers =
  let required =
    match Yojson.Safe.from_string body with
    | `Assoc fields ->
      let binding =
        match List.assoc_opt "thinking" fields with
        | Some (`Assoc fields) when List.mem_assoc "block_binding" fields -> [binding_controls_beta]
        | _ -> [] in
      let scoped =
        match List.assoc_opt "messages" fields with
        | Some (`List messages) when List.exists (function
            | `Assoc fields -> List.assoc_opt "clear_at" fields = Some (`String "next_user_message")
            | _ -> false) messages -> [turn_scoped_context_beta]
        | _ -> [] in
      binding @ scoped
    | _ -> []
  in
  match required with
  | [] -> headers
  | _ :: _ ->
    let betas, other = List.partition
        (fun (name, _) -> String.equal (String.lowercase_ascii name) "anthropic-beta") headers in
    let values = List.concat_map (fun (_, value) ->
        String.split_on_char ',' value |> List.map String.trim) betas in
    let values = List.sort_uniq String.compare (required @ values) in
    ("anthropic-beta", String.concat "," values) :: other
;;

let observe_input_transformations json =
  let transformations =
    match json with
    | `Assoc fields ->
      (match List.assoc_opt "input_transformations" fields with
       | Some (`List items) -> items
       | _ ->
         (match List.assoc_opt "message" fields with
          | Some (`Assoc fields) ->
            (match List.assoc_opt "input_transformations" fields with
             | Some (`List items) -> items
             | _ -> [])
          | _ -> []))
    | _ ->
      []
  in
  (let message =
     match json with
     | `Assoc fields ->
       (match List.assoc_opt "message" fields with
        | Some (`Assoc inner) -> inner
        | _ -> fields)
     | _ -> []
   in
   let str key =
     match List.assoc_opt key message with
     | Some (`String value) -> [ key, `String value ]
     | _ -> []
   in
   (* One line per response, including zero transformations, so a mismatch
      rate has a denominator. Carries no block contents or signatures. *)
   Diag.info "anthropic" "%s"
     (Yojson.Safe.to_string
        (`Assoc
            ((("event", `String "thinking_input_transformation_summary")
              :: str "id")
             @ str "model"
             @ [ "count", `Int (List.length transformations) ]))));
  List.iter
    (function
      | `Assoc fields ->
        let details =
          List.filter_map
            (fun key ->
               match List.assoc_opt key fields with
               | Some (`String value) -> Some (key, `String value)
               | _ -> None)
            [ "type"; "path"; "reason" ]
        in
        Diag.info "anthropic" "%s"
          (Yojson.Safe.to_string
             (`Assoc (("event", `String "thinking_input_transformation") :: details)))
      | _ -> ())
    transformations
;;

(* The Messages wire reports exclusive input: "input_tokens: Number of input
   tokens which were not read from or used to create a cache", with
   total_input_tokens = cache_read_input_tokens + cache_creation_input_tokens
   + input_tokens (platform.claude.com/docs prompt-caching, checked
   2026-08-17). {!Types.api_usage.input_tokens} is the canonical inclusive
   prompt total, so every parse of this wire shape must build through this
   checked addition. *)
type cache_creation_breakdown = Provider_http_codec.Cache_usage.cache_creation_breakdown =
  { total_input_tokens : int option
  ; ephemeral_5m_input_tokens : int option
  ; ephemeral_1h_input_tokens : int option
  ; inferred_write_lifetime : Types.cache_write_lifetime option
  ; cache_write_breakdown : Types.cache_write_breakdown option
  }

let parse_cache_creation_usage = Provider_http_codec.Cache_usage.anthropic_creation

type wire_usage = Provider_http_codec.Token_usage.anthropic_wire_usage =
  | Usage_unreported
  | Input_rejected
  | Input_reported of
      { exclusive_input_tokens : int
      ; output_tokens : int option
      ; cache : Types.reported_cache_usage
      }

let wire_usage = Provider_http_codec.Token_usage.anthropic_wire_usage
let inclusive_input = Provider_http_codec.Cache_usage.anthropic_input

let usage_of_wire_counts
      ~input_tokens
      ~output_tokens
      ~cache_creation_input_tokens
      ~cache_read_input_tokens
  : api_usage option
  =
  if output_tokens < 0 then None
  else
    inclusive_input ~exclusive:input_tokens
      ~creation:cache_creation_input_tokens ~read:cache_read_input_tokens
    |> Option.map (fun input_tokens ->
      { input_tokens; output_tokens; cache_creation_input_tokens
      ; cache_read_input_tokens; cost_usd = None })
;;

(** Parse Anthropic API response JSON into {!api_response}. *)
let parse_response json =
  let open Yojson.Safe.Util in
  let id = json |> member "id" |> to_string in
  let model = json |> member "model" |> to_string in
  let stop_reason_str = json |> member "stop_reason" |> to_string in
  let content_list = json |> member "content" |> to_list in
  let content, unreadable_tool_uses =
    let rec loop content unreadable ordinal = function
      | [] -> List.rev content, List.rev unreadable
      | block :: rest ->
        (match Api_common.content_block_of_json_result block with
         | Ok (ToolUse { id; name; input }) ->
           (* The stream reads a call that sent no arguments as the empty
              object; the body reads it the same way. *)
           let arguments = match input with `Null -> `Assoc [] | sent -> sent in
           (match Api_common.tool_call_of_json_arguments ~ordinal ~id ~name arguments with
            | Either.Left call -> loop (call :: content) unreadable (ordinal + 1) rest
            | Either.Right call -> loop content (call :: unreadable) (ordinal + 1) rest)
         | Ok
             ( ( Text _ | Thinking _ | ReasoningDetails _ | RedactedThinking _
               | ToolResult _ | ToolReference _ | Image _ | Document _ | Audio _ ) as
               content_block ) ->
           loop (content_block :: content) unreadable ordinal rest
         | Error err ->
           invalid_arg
             ("Backend_anthropic.parse_response: "
              ^ Api_common.content_block_decode_error_to_string err))
    in
    loop [] [] 0 content_list
  in
  let module Usage = Provider_http_codec.Token_usage in
  let observed, counters = Usage.anthropic_event Usage.empty json in
  let usage =
    match counters.input_tokens, counters.output_tokens with
    | Some input_tokens, Some output_tokens ->
      Some
        { input_tokens; output_tokens
        ; cache_creation_input_tokens = Option.value counters.cache_creation_input_tokens ~default:0
        ; cache_read_input_tokens = Option.value counters.cache_read_input_tokens ~default:0
        ; cost_usd = None
        }
    | None, _ | Some _, None -> None
  in
  let has_tool_blocks =
    List.exists
      (function
        | ToolUse _ -> true
        | Text _
        | Thinking _
        | ReasoningDetails _
        | RedactedThinking _
        | ToolResult _
        | ToolReference _
        | Image _
        | Document _
        | Audio _ -> false)
      content
    || unreadable_tool_uses <> []
  in
  let stop_reason =
    stop_reason_of_string stop_reason_str |> Stop_reason_wire.reconcile ~has_tool_blocks
  in
  (* A call the length limit cut off is unfinished, not unreadable. *)
  let unreadable_tool_uses =
    if stop_reason = MaxTokens then [] else unreadable_tool_uses
  in
  Usage.attach Provider_http_codec.anthropic_messages observed
    { id; model; unreadable_tool_uses; stop_reason; content; usage
    ; telemetry = Some (Types.with_reported_model ~model None)
    }
;;

let effort_for_config (config : Provider_config.t) =
  Option.map Reasoning_effort.to_string config.reasoning_effort
;;

(* Two providers share this codec and they do not share a thinking wire.
   Anthropic's is the adaptive policy the catalog declares per entry. Kimi's is
   an on/off flag: [kimi_capabilities] declares [No_thinking_control], so there
   is no effort or adaptive knob to name, and sending Claude's
   {"type":"adaptive"} to api.kimi.com is a shape nobody checked against Kimi's
   own contract. Keeping them apart in the type is what stops the next change
   to one from silently rewriting the other's wire. *)
type thinking_wire =
  | Anthropic_control of Capabilities.anthropic_thinking_control
  | Anthropic_no_policy
  | Kimi_flag

let thinking_config_for_config wire (config : Provider_config.t) =
  match wire with
  | Kimi_flag ->
    (match config.enable_thinking with
     | Some true -> Some (`Assoc [ "type", `String "enabled" ])
     | Some false -> Some (`Assoc [ "type", `String "disabled" ])
     | None -> None)
  | Anthropic_no_policy ->
    (* No catalog row declares a policy for this model, so there
       is no adaptive shape to encode. [validate_thinking_controls] refuses an
       explicit [enable_thinking] on this wire before serialization; the
       request body carries no [thinking] block. Adversarial F195. *)
    None
  | Anthropic_control mode ->
    (match config.enable_thinking, mode with
     | Some true, Capabilities.Anthropic_always_adaptive -> None
     | ( Some true
       , ( Capabilities.Anthropic_adaptive_default
         | Capabilities.Anthropic_adaptive_disabled_through_high
         | Capabilities.Anthropic_adaptive_between_tools ) ) ->
       Some (`Assoc [ "type", `String "adaptive" ])
     | Some false, (Capabilities.Anthropic_adaptive_default
                   | Capabilities.Anthropic_adaptive_disabled_through_high) ->
       Some (`Assoc [ "type", `String "disabled" ])
     | Some false, Capabilities.Anthropic_adaptive_between_tools ->
       Some (`Assoc [ "type", `String "between_tools" ])
     | Some false, Capabilities.Anthropic_always_adaptive | None, _ -> None)
;;

let validate_thinking_controls wire (config : Provider_config.t) =
  match wire with
  | Kimi_flag -> Provider_config.validate_reasoning_effort_request config
  | Anthropic_no_policy ->
    (match config.enable_thinking with
     | Some (true | false) ->
       Error
         (Printf.sprintf
            "model %S has no catalog-declared Anthropic thinking-control policy; an \
             explicit enable_thinking value cannot be encoded safely"
            config.model_id)
     | None -> Provider_config.validate_reasoning_effort_request config)
  | Anthropic_control mode ->
  match mode, config.enable_thinking, config.reasoning_effort with
  (* Sonnet 5.5's lowest mode still thinks between tools. Its API accepts
     only low/medium/high here; an omitted effort uses its high default.
     https://platform.claude.com/docs/en/build-with-claude/effort *)
  | Capabilities.Anthropic_adaptive_between_tools, Some false,
    (None | Some (Reasoning_effort.Low | Medium | High)) ->
    Provider_config.validate_reasoning_effort_request config
  | Capabilities.Anthropic_adaptive_between_tools, Some false,
    Some (Reasoning_effort.None_ | Minimal | XHigh | Max | Ultra) ->
    Error
      (Printf.sprintf
         "model %S between_tools thinking accepts only low, medium or high effort"
         config.model_id)
  (* Haiku 5.5 permits disabled thinking at low through high effort.
     This policy is declared by the model row, not inferred from its name. *)
  | Capabilities.Anthropic_adaptive_disabled_through_high, Some false,
    (None | Some (Reasoning_effort.Low | Medium | High)) ->
    Provider_config.validate_reasoning_effort_request config
  | Capabilities.Anthropic_adaptive_disabled_through_high, Some false,
    Some (Reasoning_effort.None_ | Minimal | XHigh | Max | Ultra) ->
    Error
      (Printf.sprintf
         "model %S disabled thinking accepts only low, medium or high effort"
         config.model_id)
  | _, Some false,
    Some
      ((Reasoning_effort.None_ | Minimal | Low | Medium | High | XHigh | Max | Ultra)
       as effort) ->
    Error
      (Printf.sprintf
         "model %S cannot set reasoning_effort %S when enable_thinking=false"
         config.model_id
         (Reasoning_effort.to_string effort))
  | Capabilities.Anthropic_always_adaptive, Some false, None ->
    Error
      (Printf.sprintf
         "model %S cannot disable always-on adaptive thinking"
         config.model_id)
  | ( ( Capabilities.Anthropic_adaptive_default
      | Capabilities.Anthropic_adaptive_disabled_through_high
      | Capabilities.Anthropic_adaptive_between_tools
      | Capabilities.Anthropic_always_adaptive )
    , (None | Some (true | false))
    , ( None
      | Some
          ( Reasoning_effort.None_
          | Reasoning_effort.Minimal
          | Reasoning_effort.Low
          | Reasoning_effort.Medium
          | Reasoning_effort.High
          | Reasoning_effort.XHigh
          | Reasoning_effort.Max
          | Reasoning_effort.Ultra ) ) ) ->
    Provider_config.validate_reasoning_effort_request config
;;

let output_config_for_config (config : Provider_config.t) =
  let output_format =
    match config.response_format with
    | JsonSchema schema -> Some (Types.json_schema_domain schema)
    | JsonMode | Off -> None
  in
  let fields =
    match output_format with
    | Some schema ->
      [ "format", `Assoc [ "type", `String "json_schema"; "schema", schema ] ]
    | None -> []
  in
  let fields =
    match effort_for_config config with
    | Some effort -> ("effort", `String effort) :: fields
    | None -> fields
  in
  match fields with
  | [] -> None
  | _ :: _ -> Some (`Assoc (List.rev fields))
;;

(* The Messages API requires [max_tokens] on every request, so this wire
   cannot express omission the way the optional-field envelopes do (#2517).
   Explicit required-envelope policy, distinct from the optional-envelope
   policy that [Backend_openai_request.output_token_receipt] applies to the
   other wires:
   - caller [Some n] -> clamped to the catalog ceiling with a one-shot
     WARN (the clamp is [Backend_openai_request.output_token_receipt]'s).
   - caller [None] -> the model-catalog maximum or the caller's declared
     capability-override maximum. This is AGENT_CORE's explicit required-envelope
     fallback, not a claim that the provider supplies that value as its
     default. The receipt preserves which declaration supplied the value;
     callers that need a smaller request bound can still pass one explicitly.
   - neither declared -> fail loudly naming the model; an invented
     constant is shared by thinking and answer and silently truncates
     long reasoning. *)
let required_output_token_receipt (config : Provider_config.t) =
  let envelope =
    Provider_http_codec.output_token_envelope Provider_http_codec.anthropic_messages
  in
  match Input_budget.resolve_output_token_receipt ~envelope config with
  | Ok receipt ->
    Backend_openai_request.warn_if_output_token_clamped
      ~model_id:config.model_id
      receipt;
    Ok receipt
  | Error _ as err -> err
;;

let required_output_token_error_message (config : Provider_config.t) = function
  | Types.Required_output_token_ceiling_missing ->
    Printf.sprintf
      "Backend_anthropic.required_output_token_receipt: model %s declares no \
       max_output_tokens and the caller passed none; the Anthropic Messages API requires \
       max_tokens — declare max_output_tokens in the model catalog, provide an explicit \
       capability override, or pass ~max_tokens"
      config.model_id
;;

let required_output_token_value receipt =
  match Types.output_token_receipt_effective receipt with
  | Some value -> value
  | None ->
    invalid_arg
      "Backend_anthropic: required output-token receipt has no effective wire value"
;;

(* What the body is built for. Counting its tokens carries no output limit,
   sampling or streaming. *)
type request_mode =
  | Completion of
      { output_token_receipt : Types.output_token_receipt
      ; stream : bool
      }
  | Count_tokens

let project_history = Anthropic_history.project

let retained_prefix_reasoning_indices ~config ~tools messages =
  Anthropic_history.read ~tools config messages
  |> Result.map (fun (history : Anthropic_history.t) ->
    Option.map
      (fun (_ : Reasoning_history_projection.prefix_verdict) ->
         List.concat_map
           (fun (row : Anthropic_history.row) ->
              if content_has_reasoning_artifact row.message.content
              then row.sources
              else [])
           history.rows)
      history.prefix)
;;

let refuse reason = invalid_arg ("Backend_anthropic.build_request: " ^ reason)

let admitted = function
  | Ok value -> value
  | Error reason -> refuse reason
;;

let check_controls ~request_mode ~wire (config : Provider_config.t) =
  admitted (Provider_config.validate_tool_choice_request config);
  (match request_mode, config.seed with
   | Completion _, Some _ ->
     refuse
       (Printf.sprintf
          "the Anthropic Messages wire does not support seed for model %S"
          config.model_id)
   | Count_tokens, (Some _ | None) | Completion _, None -> ());
  admitted (validate_thinking_controls wire config)
;;

let check_ends_with_a_user_turn ~wire (config : Provider_config.t) messages =
  let ends_with_the_assistant =
    match List.rev messages with
    | (last : message) :: _ -> last.role = Assistant
    | [] -> false
  in
  match wire with
  | Kimi_flag -> ()
  | Anthropic_control _ | Anthropic_no_policy ->
    if ends_with_the_assistant
       && not (Input_budget.capabilities_of_config config).supports_assistant_prefill
    then
      refuse
        (Printf.sprintf
           "model %S does not accept a final assistant prefill; end messages with a user turn"
           config.model_id)
;;

(* Counting tokens caches nothing, so it asks for no breakpoint on the
   history. *)
let history_cache ~request_mode ~wire ~tools (config : Provider_config.t) messages =
  match request_mode with
  | Count_tokens -> Anthropic_cache.unmarked
  | Completion _ ->
    if not
         (config.cache_system_prompt
          && (Input_budget.capabilities_of_config config).supports_prompt_caching)
    then Anthropic_cache.unmarked
    else (
      match wire with
      | Kimi_flag -> Anthropic_cache.automatic
      | Anthropic_control _ | Anthropic_no_policy ->
        Anthropic_cache.mark_history
          ~caller_marked_tool:(List.exists Anthropic_head.holds_marker tools)
          messages)
;;

let row_to_json ~wire ~cache_control ~(cache : Anthropic_cache.history) ~policy position
      (row : Anthropic_history.row)
  =
  match wire with
  | Kimi_flag when not (Message_origin_lowering.is_turn_scoped_context policy row.message) ->
    Api_common.kimi_message_to_json row.message
  | Kimi_flag | Anthropic_control _ | Anthropic_no_policy ->
    if List.mem position cache.rows
    then Anthropic_history.message_to_json ~cache_control ~policy row.message
    else Anthropic_history.message_to_json ~policy row.message
;;

let conversation_fields ~request_mode ~cache_control ~(cache : Anthropic_cache.history)
      (config : Provider_config.t) rows
  =
  let model = "model", `String config.model_id in
  let messages = "messages", `List rows in
  match request_mode with
  | Count_tokens -> [ model; messages ]
  | Completion { output_token_receipt; stream } ->
    (if cache.automatic then [ "cache_control", cache_control ] else [])
    @ [ model
      ; "max_tokens", `Int (required_output_token_value output_token_receipt)
      ; messages
      ; "stream", `Bool stream
      ]
;;

let sampling_fields ~request_mode (config : Provider_config.t) =
  match request_mode with
  | Count_tokens -> []
  | Completion _ ->
    if Option.is_some config.min_p
    then
      Backend_openai_request.warn_capability_drop ~model_id:config.model_id ~field:"min_p";
    let dialect = Reasoning_dialect.for_provider_config config in
    let add parameter value fields =
      match value with
      | Some value ->
        Backend_openai_request.add_sampling_field dialect config parameter value fields
      | None -> fields
    in
    []
    |> add Capabilities.Temperature (Option.map (fun value -> `Float value) config.temperature)
    |> add Capabilities.Top_p (Option.map (fun value -> `Float value) config.top_p)
    |> add Capabilities.Top_k (Option.map (fun value -> `Int value) config.top_k)
;;

(* The catalog policies of Sonnet and Haiku 5.5. Their adaptive wire accepts
   binding controls; between_tools and disabled do not. The server validates
   the actual serialized prefix, including any intentional window or
   tool-schema changes. *)
let binds_prefix_mismatch ~request_mode ~wire (config : Provider_config.t) =
  let declared =
    match wire with
    | Anthropic_control
        ( Capabilities.Anthropic_adaptive_between_tools
        | Capabilities.Anthropic_adaptive_disabled_through_high ) -> true
    | Anthropic_control
        (Capabilities.Anthropic_adaptive_default | Capabilities.Anthropic_always_adaptive)
    | Anthropic_no_policy
    | Kimi_flag -> false
  in
  match request_mode, config.enable_thinking with
  | Completion _, Some true ->
    declared && Env_parse.bool_env ~default:true drop_block_env_var
  | Completion _, (Some false | None) | Count_tokens, (Some _ | None) -> false
;;

let thinking_fields ~request_mode ~wire config =
  match thinking_config_for_config wire config with
  | Some (`Assoc fields) when binds_prefix_mismatch ~request_mode ~wire config ->
    let binding = `Assoc [ "prefix_mismatch_behavior", `String "drop_block" ] in
    [ "thinking", `Assoc (("block_binding", binding) :: fields) ]
  | Some thinking -> [ "thinking", thinking ]
  | None -> []
;;

let tools_fields ~cache_control (config : Provider_config.t) tools =
  match Anthropic_head.tools config tools with
  | [] -> []
  | tools when Anthropic_head.all_deferred tools ->
    refuse "at least one tool must have defer_loading=false"
  | tools when config.cache_system_prompt ->
    [ "tools", `List (Anthropic_head.mark_last_loaded_tool ~cache_control tools) ]
  | tools -> [ "tools", `List tools ]
;;

(* The Messages API reads [disable_parallel_tool_use] inside the
   [tool_choice] object, and silently ignores the same key at the top level.
   https://docs.anthropic.com/en/api/messages *)
let tool_choice_fields ~tools_present (config : Provider_config.t) =
  let one_at_a_time =
    Capabilities.effective_disable_parallel_tool_use
      ~caller_disabled:config.disable_parallel_tool_use
      ~supports_parallel_tool_calls:
        (Input_budget.capabilities_of_config config).supports_parallel_tool_calls
      ~tools_present
  in
  let disable = "disable_parallel_tool_use", `Bool true in
  match Option.map tool_choice_to_json config.tool_choice with
  | Some (`Assoc choice) when one_at_a_time -> [ "tool_choice", `Assoc (disable :: choice) ]
  | Some choice -> [ "tool_choice", choice ]
  | None when one_at_a_time && tools_present ->
    [ "tool_choice", `Assoc [ "type", `String "auto"; disable ] ]
  | None -> []
;;

let build_request_payload ~request_mode ~wire ~(config : Provider_config.t) ~messages ~tools =
  check_controls ~request_mode ~wire config;
  let history =
    Anthropic_history.read ~tools config messages
    |> Result.map_error Reasoning_history_projection.error_to_string
    |> admitted
  in
  let stream =
    match request_mode with
    | Completion { stream; _ } -> stream
    | Count_tokens -> false
  in
  Anthropic_history.observe ~stream history;
  let sent = List.map (fun (row : Anthropic_history.row) -> row.message) history.rows in
  check_ends_with_a_user_turn ~wire config sent;
  let cache_control = Anthropic_cache.marker ~extended_ttl:config.cache_extended_ttl in
  let cache = history_cache ~request_mode ~wire ~tools config sent in
  let rows =
    List.mapi (row_to_json ~wire ~cache_control ~cache ~policy:history.policy) history.rows
  in
  let conversation = conversation_fields ~request_mode ~cache_control ~cache config rows in
  let system =
    match Anthropic_head.system ~cache_control:(Some cache_control) config with
    | Some system -> [ "system", system ]
    | None -> []
  in
  let sampling = sampling_fields ~request_mode config in
  let thinking = thinking_fields ~request_mode ~wire config in
  let output_config =
    match output_config_for_config config with
    | Some output_config -> [ "output_config", output_config ]
    | None -> []
  in
  let offered = tools_fields ~cache_control config tools in
  let tool_choice = tool_choice_fields ~tools_present:(tools <> []) config in
  let message_rows =
    match request_mode, wire with
    | Completion _, (Anthropic_control _ | Anthropic_no_policy) ->
      Some
        { Request_wire_observer.input_message_count = List.length messages
        ; source_indices_by_wire_row =
            List.map (fun (row : Anthropic_history.row) -> row.sources) history.rows
        }
    | Completion _, Kimi_flag
    | Count_tokens, (Anthropic_control _ | Anthropic_no_policy | Kimi_flag) -> None
  in
  { json =
      `Assoc
        (List.concat
           [ tool_choice; offered; output_config; thinking; sampling; system; conversation ])
  ; message_rows
  }
;;

(* [None] for a provider that does not speak the Messages wire. *)
let thinking_wire_of ~control (config : Provider_config.t) =
  match config.kind with
  | Provider_config.Kimi -> Some Kimi_flag
  | Provider_config.Anthropic ->
    Some
      (match control with
       | Some mode -> Anthropic_control mode
       | None -> Anthropic_no_policy)
  | Provider_config.OpenAI_compat
  | Provider_config.Ollama
  | Provider_config.Gemini
  | Provider_config.Glm -> None
;;

let build_request_artifact_with_thinking_control
      ?(stream = false)
      ~anthropic_thinking_control
      ~config
      ~messages
      ?(tools = [])
      ()
  =
  required_output_token_receipt config
  |> Result.map (fun output_token_receipt ->
    let wire =
      match thinking_wire_of ~control:anthropic_thinking_control config with
      | Some wire -> wire
      | None ->
        refuse
          ("unsupported provider kind " ^ Provider_config.string_of_provider_kind config.kind)
    in
    let payload =
      build_request_payload
        ~request_mode:(Completion { output_token_receipt; stream })
        ~wire
        ~config
        ~messages
        ~tools
    in
    Request_artifact_internal.create ~payload ~output_token_receipt)
;;

(* Legacy/non-exact boundary. Exact output never calls this resolver-backed
   wrapper; it calls [build_request_artifact_with_thinking_control] with the
   snapshot-frozen option, including an explicit [None]. *)
let nonexact_anthropic_thinking_control (config : Provider_config.t) =
  Provider_config.anthropic_thinking_control config
;;

let nonexact_thinking_wire config =
  thinking_wire_of ~control:(nonexact_anthropic_thinking_control config) config
;;

let validate_nonexact_thinking_controls config =
  match nonexact_thinking_wire config with
  | Some wire -> validate_thinking_controls wire config
  | None -> Ok ()
;;

let build_request_artifact ?stream ~config ~messages ?tools () =
  build_request_artifact_with_thinking_control
    ?stream
    ~anthropic_thinking_control:(nonexact_anthropic_thinking_control config)
    ~config
    ~messages
    ?tools
    ()
;;

let build_request ?stream ~config ~messages ?tools () =
  match build_request_artifact ?stream ~config ~messages ?tools () with
  | Ok artifact -> request_payload artifact
  | Error error -> invalid_arg (required_output_token_error_message config error)
;;

let build_count_tokens_request ~config ~messages ?(tools = []) () =
  match nonexact_thinking_wire config with
  | Some wire ->
    let payload =
      build_request_payload ~request_mode:Count_tokens ~wire ~config ~messages ~tools
    in
    Yojson.Safe.to_string payload.json
  | None ->
    invalid_arg
      ("Backend_anthropic.build_count_tokens_request: Anthropic-compatible Messages "
       ^ "provider required")
;;

let transmitted_reasoning_prefix
      ~(config : Provider_config.t)
      ~messages
      ~tools
      ~response_content
      ()
  =
  (* This backend records for the Anthropic kind only; every other kind it
     can serve returns None, and replay fails closed. (Gemini binds
     signatures too and gets its own adoption separately.) The digest covers
     the system prompt, the tools and the projected messages, which the
     request serializes the same way whether or not its body was admitted
     ahead of dispatch, so one reading serves both paths. *)
  match config.kind with
  | Provider_config.Anthropic when content_has_reasoning_artifact response_content ->
    (match Anthropic_history.read ~tools config messages with
     | Ok { prefix = Some verdict; _ } ->
       Some
         { Types.Reasoning_prefix.request_digest = verdict.final_digest
         ; message_digest =
             Reasoning_history_projection.content_wire_digest
               ~encode_block:Anthropic_history.content_block_to_json
               response_content
         }
     | Ok { prefix = None; _ } | Error _ -> None)
  | Provider_config.Anthropic
  | Provider_config.Kimi
  | Provider_config.OpenAI_compat
  | Provider_config.Ollama
  | Provider_config.Gemini
  | Provider_config.Glm -> None
;;
