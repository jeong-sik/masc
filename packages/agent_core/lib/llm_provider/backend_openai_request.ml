(** OpenAI-compatible request body building.

    Extracted from {!Backend_openai} so the top-level backend module can stay
    a compatibility facade over request construction, response parsing, and
    message serialization. *)

open Types

type payload =
  { json : Yojson.Safe.t
  ; rows : Request_wire_observer.chat_rows option
  }

type request_artifact = payload Request_artifact_internal.t

let request_json artifact = (Request_artifact_internal.payload artifact).json
let request_message_rows artifact = (Request_artifact_internal.payload artifact).rows
let request_payload artifact = Yojson.Safe.to_string (request_json artifact)
let request_output_token_receipt = Request_artifact_internal.output_token_receipt

(* ── Capability-drop WARN dedup ────────────────────────── *)

(** One-shot stderr WARN table, keyed by ([model_id], [field_name]).
    Reached from the capability-gated drop branches in {!build_request}
    so operators see exactly which sampling field their config was
    trying to send for which model, without the per-request WARN spam
    that would otherwise fire on every automated turn. Double-warning on
    a race is harmless and only happens once per key. *)
let capability_drop_warned : (string * string, unit) Hashtbl.t = Hashtbl.create 16

let dialect_ignored_warned : (string * string, unit) Hashtbl.t = Hashtbl.create 16

(* Serializes the mem→replace one-shot bookkeeping on both tables: agent
   fibers run on pool domains and OCaml 5 domains preempt without suspension
   points, so concurrent mem/replace (and the table resize it may trigger)
   is not cooperative-safe even though a double warning itself would be.
   Stdlib.Mutex, not Eio.Mutex: these warnings are also reached from unit
   tests and other non-Eio callers, where an Eio rw lock raises
   Effect.Unhandled and poisons the mutex (5ec4d5ff6b / #49900). *)
let warned_table_mutex = Stdlib.Mutex.create ()

let max_warned_table_entries = 4096

let record_warned_once table key =
  Stdlib.Mutex.protect warned_table_mutex (fun () ->
    if Hashtbl.mem table key
    then false
    else (
      if Hashtbl.length table >= max_warned_table_entries then Hashtbl.clear table;
      Hashtbl.replace table key ();
      true))
;;

let warn_capability_drop ~model_id ~field =
  let key = model_id, field in
  if record_warned_once capability_drop_warned key
  then (
    Metrics.deliver (fun () -> (Metrics.get_global ()).on_capability_drop ~model_id ~field);
    Diag.warn
      "backend_openai"
      "dropping request field %s for model %s: capability record reports supports_%s = \
       false. Update this model's row in models.toml if it actually supports it, \
       otherwise remove the field from your request config."
      field
      model_id
      field)
;;

let warn_dialect_ignored ~model_id ~parameter =
  let field = Capabilities.sampling_parameter_to_string parameter in
  let key = model_id, field in
  if record_warned_once dialect_ignored_warned key
  then
    Diag.warn
      "backend_openai"
      "dropping request field %s for model %s: the selected reasoning dialect suppresses \
       this sampling parameter."
      field
      model_id
;;

(* A clamp is not a drop: the field stays on the wire at the ceiling. It shares
   the one-shot table and the metrics hook with the drop warning under the
   "max_tokens:clamp" field, which is what operators and tests key on, but says
   what happened: the requested value, the ceiling that replaced it, and where
   the ceiling came from. The old text claimed a capability record reported
   "supports_max_tokens:clamp = false", which reads as a dropped field and hid
   a ceiling above the provider's real limit (glm-4.6v, 2026-09-07). *)
let warn_output_token_clamp ~model_id ~receipt =
  let field = "max_tokens:clamp" in
  let key = model_id, field in
  if record_warned_once capability_drop_warned key
  then (
    Metrics.deliver (fun () -> (Metrics.get_global ()).on_capability_drop ~model_id ~field);
    let show = function
      | Some n -> string_of_int n
      | None -> "-"
    in
    let source =
      match Types.output_token_receipt_ceiling_source receipt with
      | Some Types.Catalog_model -> "catalog model row"
      | Some Types.Declared_capability_override -> "declared capability override"
      | Some Types.Provider_default -> "provider default"
      | None -> "-"
    in
    Diag.warn
      "backend_openai"
      "clamping max_tokens %s to the output ceiling %s (%s) for model %s: the request \
       asked above what the capability record admits, and the ceiling is what reaches \
       the wire."
      (show (Types.output_token_receipt_requested receipt))
      (show (Types.output_token_receipt_ceiling receipt))
      source
      model_id)
;;

let add_sampling_field
      ?wire_field
      dialect
      (config : Provider_config.t)
      parameter
      value
      body
  =
  let field =
    Option.value
      wire_field
      ~default:(Capabilities.sampling_parameter_to_string parameter)
  in
  if
    Reasoning_dialect.ignores_sampling_param
      dialect
      ~enable_thinking:config.enable_thinking
      parameter
  then (
    warn_dialect_ignored ~model_id:config.model_id ~parameter;
    body)
  else (field, value) :: body
;;

(* ── Request building ──────────────────────────────────── *)

let effective_tool_choice (config : Provider_config.t) =
  match config.kind, config.tool_choice with
  | ( (Provider_config.Anthropic | Kimi | OpenAI_compat | Ollama | Gemini | Glm)
    , (Some None_ | None) ) -> None
  | Provider_config.Glm, Some Any ->
    Some (Backend_openai_serialize.tool_choice_to_openai_json Any)
  | ( (Anthropic | Kimi | OpenAI_compat | Ollama | Gemini)
    , Some ((Auto | Any | Tool _) as choice) )
  | Glm, Some ((Auto | Tool _) as choice) ->
    (match Provider_config.validate_tool_choice_request config with
     | Error reason ->
       invalid_arg
         (Printf.sprintf "Backend_openai_request.effective_tool_choice: %s" reason)
     | Ok () -> Some (Backend_openai_serialize.tool_choice_to_openai_json choice))
;;

let effective_tools (config : Provider_config.t) tools =
  match config.tool_choice with
  | Some None_ -> []
  | Some (Auto | (Any | Tool _)) | None -> tools
;;

let structured_schema_of_config (config : Provider_config.t) =
  match config.response_format with
  | JsonSchema schema -> Some schema
  | JsonMode | Off -> None
;;

let openai_json_schema_payload (schema : Types.json_schema) : Yojson.Safe.t =
  match schema with
  | Types.Named_schema _ -> Types.json_schema_to_json schema
  | Types.Raw_schema domain_schema ->
    `Assoc
      [ "name", `String (Provider_config.structured_output_name_of_schema domain_schema)
      ; "schema", domain_schema
      ; "strict", `Bool true
      ]
;;

let response_format_to_openai_json = function
  | Types.Off -> None
  | Types.JsonMode -> Some (`Assoc [ "type", `String "json_object" ])
  | Types.JsonSchema schema ->
    Some
      (`Assoc
          [ "type", `String "json_schema"
          ; "json_schema", openai_json_schema_payload schema
          ])
;;

(** Build Openai Chat Completions request body from {!Provider_config.t}.
    Returns a JSON string ready for HTTP POST. *)
let response_format_of_config (config : Provider_config.t) =
  match structured_schema_of_config config with
  | Some schema ->
    let dialect =
      match Provider_http_codec.of_config config with
      | Provider_http_codec.Openai_chat ->
        (match Provider_config.capabilities_for_config_model config with
         | Some caps -> caps.Capabilities.json_schema_dialect
         | None -> Capabilities.Openai_json_schema)
      | Provider_http_codec.Anthropic_messages
      | Provider_http_codec.Openai_responses
      | Provider_http_codec.Ollama_chat
      | Provider_http_codec.Gemini_generate_content
      | Provider_http_codec.Glm_chat -> Capabilities.Openai_json_schema
    in
    (match dialect with
     | Capabilities.Openai_json_schema ->
       response_format_to_openai_json (Types.JsonSchema schema)
     | Capabilities.Json_object_schema ->
       let schema = Types.json_schema_domain schema in
       Some (`Assoc [ "type", `String "json_object"; "schema", schema ]))
  | None when config.response_format = JsonMode ->
    response_format_to_openai_json Types.JsonMode
  | None -> None
;;

(* Output-token ceiling and receipt resolution live in {!Input_budget}
   so pre-flight admission, request serializers, and MASC window signals
   share one pure computation; this wrapper adds the serialization-time
   one-shot clamp warning. *)
let warn_if_output_token_clamped ~model_id receipt =
  match Types.output_token_receipt_policy receipt with
  | Types.Explicit_clamped -> warn_output_token_clamp ~model_id ~receipt
  | Omitted
  | Explicit
  | Required_catalog_fallback
  | Required_capability_override_fallback -> ()
;;

let output_token_receipt ~envelope (config : Provider_config.t) =
  let receipt = Input_budget.optional_output_token_receipt ~envelope config in
  warn_if_output_token_clamped ~model_id:config.model_id receipt;
  receipt
;;

(* Shared tool_choice emission gate for the Chat and Responses envelopes.
   Explicit forcing ([Any] / [Tool _]) is caller intent and always reaches
   [effective_tool_choice], which fails closed on unsupported forcing.
   Advisory [Auto] is emitted only when the resolved capability record says
   the model supports tool_choice.
   [None_] / absent tool_choice resolve to [None] in
   [effective_tool_choice], so the gate value is irrelevant for them. *)
let should_emit_tool_choice (config : Provider_config.t) =
  match config.tool_choice with
  | Some (Any | Tool _) -> true
  | Some (Auto | None_) | None -> (Input_budget.capabilities_of_config config).supports_tool_choice
;;

(* ── Messages ──────────────────────────────────────────── *)

let refuse error = invalid_arg ("Backend_openai_request: " ^ error)

(* agent-core boundary — degrade a document, an image or a sound the model or
   this wire cannot take to a named text placeholder before serialization,
   rather than relabelling it as another modality or rejecting the whole
   request. Rejection retroactively broke every later turn of any conversation
   that already held such a block in its history; degrading keeps the turn live
   while still refusing to send the block as something else. A tool result's
   media counts too: [Tool_result_projection.with_image_followups] would send
   it as parts the endpoint rejects or drops. *)
let representable (caps : Capabilities.capabilities) messages =
  let messages, _documents_degraded =
    Api_common.degrade_document_messages
      ~wire_form:Api_common.Document_chat_file_part
      ~supports_document_input:caps.supports_document_input
      messages
  in
  let messages, _images_degraded =
    Api_common.degrade_image_messages
      ~supports_image_input:caps.supports_image_input
      messages
  in
  let messages, _audio_degraded =
    Api_common.degrade_audio_messages
      ~supports_audio_input:caps.supports_audio_input
      messages
  in
  messages
;;

(* agent-core boundary: inject the chat-template thinking token into the system turn for
   [Chat_template_token] rows, mirroring [backend_ollama]. Without this the
   toggle is a silent no-op on the OpenAI-compat wire ([request_control_fields]
   emits no JSON field for this format) and the model can return a
   blank-content 200 that parses as an empty turn. Caps-gated, so non-token
   models produce byte-identical wire bytes. *)
let system_prompt (config : Provider_config.t) caps =
  Backend_openai_serialize.system_prompt_with_thinking_token
    ~thinking_requested:(Backend_openai_serialize.thinking_requested ~default:false config)
    ~config
    ~caps
;;

let history_of_messages ~stream ~tools_present config (caps : Capabilities.capabilities) messages =
  let replay_capability =
    match
      Reasoning_dialect.replay_capability_for_provider_config ~tools_present config
    with
    | Ok capability -> capability
    | Error detail -> refuse ("invalid reasoning target: " ^ detail)
  in
  let control_lowering =
    match Message_origin_lowering.policy_for_provider_config config with
    | Ok policy -> policy
    | Error error -> refuse (Message_origin_lowering.error_to_string error)
  in
  match
    Backend_openai_serialize.dialect_messages_of_history
      ~content_inline_reasoning:caps.content_inline_reasoning
      ~control_lowering
      ~assistant_tool_content_format:caps.assistant_tool_content_format
      ~replay_capability
      ~stream
      (Reasoning_dialect.for_provider_config config)
      (representable caps messages)
  with
  | Error error -> refuse (Reasoning_history_projection.error_to_string error)
  | Ok (history : Backend_openai_serialize.history) ->
    let standing, placement =
      Chat_message.place_system_prompt control_lowering (system_prompt config caps)
        history.standing
    in
    let rows =
      match history.sources, placement with
      | None, _ | Some _, Chat_message.Combined -> None
      | Some source_by_row, (Chat_message.Separate | No_prompt) ->
        Some
          { Request_wire_observer.history_length = List.length messages
          ; system_prefix = (placement = Chat_message.Separate)
          ; source_by_row
          }
    in
    { history with standing }, rows
;;

(* ── Prompt cache ──────────────────────────────────────── *)

(* How this request asks for its prompt to be cached. *)
type cache_request =
  | With_fields of (string * Yojson.Safe.t) list
      (** Fields of the request, or none. *)
  | With_mark of
      { mark : Chat_message.cache_mark
        (** Goes at the end of what later requests send again, so the turn's
            own context is not billed as a cache write. *)
      ; marked : (string * Yojson.Safe.t) list
      ; unmarked : (string * Yojson.Safe.t) list
        (** The fields when no message can carry the mark. *)
      }

let explicit_cache_mode = "prompt_cache_options", `Assoc [ "mode", `String "explicit" ]

let cache_request (config : Provider_config.t) (caps : Capabilities.capabilities) =
  match
    caps.prompt_cache_wire, caps.supports_explicit_cache_opt_out, config.cache_system_prompt
  with
  | Openrouter_top_level_cache_control, _, true ->
    let control =
      `Assoc
        (("type", `String "ephemeral")
         :: (if config.cache_extended_ttl then [ "ttl", `String "1h" ] else []))
    in
    With_mark
      { mark = Cache_control control; marked = []; unmarked = [ "cache_control", control ] }
  | Kimi_prompt_cache_options, _, true ->
    let ttl = if config.cache_extended_ttl then "1h" else "5m" in
    With_fields
      [ "prompt_cache_options", `Assoc [ "mode", `String "implicit"; "ttl", `String ttl ] ]
  | No_prompt_cache_wire, true, true ->
    (* Never emit 0-breakpoint explicit mode when caching is enabled. *)
    With_mark
      { mark = Explicit_breakpoint; marked = [ explicit_cache_mode ]; unmarked = [] }
  | No_prompt_cache_wire, true, false ->
    (* 1-shot explicit opt-out (0 breakpoints): disables automatic 1.25x
       cache write on declared OpenRouter GPT-5.6 / GPT-6 rows. *)
    With_fields [ explicit_cache_mode ]
  | (Openrouter_top_level_cache_control | Kimi_prompt_cache_options), _, false
  | No_prompt_cache_wire, false, _
  | Gemini_explicit_cached_content, _, _ -> With_fields []
;;

let cached_messages config caps (history : Backend_openai_serialize.history) =
  let turn_local = List.map Chat_message.to_json history.turn_local in
  let as_they_are () = List.map Chat_message.to_json history.standing @ turn_local in
  match cache_request config caps with
  | With_fields fields -> as_they_are (), fields
  | With_mark { mark; marked; unmarked } ->
    let standing =
      match turn_local with
      | [] -> None
      | _ :: _ -> Chat_message.mark_last mark history.standing
    in
    (match standing with
     | Some standing -> standing @ turn_local, marked
     | None -> as_they_are (), unmarked)
;;

(* ── Fields ────────────────────────────────────────────── *)

(* Model-scoped field name (#3317 family): reasoning-era OpenAI models
   reject [max_tokens] outright ("Use 'max_completion_tokens' instead",
   gpt-5.5 live probe 2026-09-07) and count hidden reasoning tokens
   inside the completion budget. The omit/clamp policy of
   [output_token_receipt] is unchanged — only which wire field carries the
   resolved value. *)
let output_budget_fields (caps : Capabilities.capabilities) receipt =
  match Types.output_token_receipt_effective receipt with
  | None -> []
  | Some tokens ->
    let field =
      match caps.chat_output_budget_field with
      | Chat_max_tokens -> "max_tokens"
      | Chat_max_completion_tokens -> "max_completion_tokens"
    in
    [ field, `Int tokens ]
;;

(* A parameter the model does not take is dropped with one warning per model
   and field, because a silent drop of a user-supplied value is a debugging
   hazard (Glm review on #830) and a warning on every request would spam under
   high-throughput agents. *)
let sampling_fields dialect (config : Provider_config.t) (caps : Capabilities.capabilities) =
  let add parameter ~supported value fields =
    match value with
    | None -> fields
    | Some value when supported -> add_sampling_field dialect config parameter value fields
    | Some _ ->
      warn_capability_drop
        ~model_id:config.model_id
        ~field:(Capabilities.sampling_parameter_to_string parameter);
      fields
  in
  let number = Option.map (fun value -> `Float value) in
  let count = Option.map (fun value -> `Int value) in
  []
  |> add Capabilities.Temperature ~supported:true (number config.temperature)
  |> add Capabilities.Top_p ~supported:true (number config.top_p)
  |> add Capabilities.Top_k ~supported:caps.supports_top_k (count config.top_k)
  |> add Capabilities.Min_p ~supported:caps.supports_min_p (number config.min_p)
;;

let reasoning_control_fields dialect (config : Provider_config.t) =
  (match Provider_config.validate_reasoning_effort_request config with
   | Ok () -> ()
   | Error reason ->
     invalid_arg
       (Printf.sprintf "Backend_openai_request.normalized_reasoning_effort: %s" reason));
  match
    Reasoning_dialect.request_control_fields
      Reasoning_dialect.Chat_completions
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

let tool_choice_fields config =
  if should_emit_tool_choice config
  then
    effective_tool_choice config
    |> Option.map (fun choice -> "tool_choice", choice)
    |> Option.to_list
  else []
;;

let tools_fields (config : Provider_config.t) (caps : Capabilities.capabilities) = function
  | [] -> []
  | _ :: _ as tools ->
    let tool_json =
      match caps.tool_schema_conformance with
      | Rich_json_schema -> Backend_openai_serialize.build_openai_tool_json
      | Conformant_subset_required -> Backend_openai_serialize.conformant_tool_json
    in
    let disable_parallel =
      Capabilities.effective_disable_parallel_tool_use
        ~caller_disabled:config.disable_parallel_tool_use
        ~supports_parallel_tool_calls:caps.supports_parallel_tool_calls
        ~tools_present:true
    in
    Backend_openai_serialize.parallel_tool_calls_fields ~disable_parallel ~tools_present:true
    @ [ "tools", `List (List.map tool_json tools) ]
;;

let response_format_fields config =
  response_format_of_config config
  |> Option.map (fun format -> "response_format", format)
  |> Option.to_list
;;

(* llama-server streams prompt_progress chunks during prefill when asked,
   so a long cold prefill produces SSE events instead of silence — the
   first-event and idle deadlines then measure actual liveness rather
   than time-to-first-token. Declared per binding (runtime.toml
   [provider.model] return-progress), like keep_alive/num_ctx; servers
   without the extension ignore the field. Meaningless without stream. *)
let stream_fields ~stream (config : Provider_config.t) =
  if not stream
  then []
  else
    (if config.return_progress then [ "return_progress", `Bool true ] else [])
    @ [ "stream", `Bool true ]
;;

let seed_fields (config : Provider_config.t) (caps : Capabilities.capabilities) =
  match config.seed with
  | None -> []
  | Some seed when caps.supports_seed -> [ "seed", `Int seed ]
  | Some _ ->
    invalid_arg
      (Printf.sprintf
         "Backend_openai_request.build_request: model %S does not support seed"
         config.model_id)
;;

let cache_session_fields config =
  match
    ( Provider_config.cache_session_wire config
    , Provider_config.validated_cache_session_key config )
  with
  | Capabilities.No_cache_session_wire, (Some _ | None)
  | (Openrouter_session_id | Prompt_cache_key), None -> []
  | Openrouter_session_id, Some key -> [ "session_id", `String key ]
  | Prompt_cache_key, Some key -> [ "prompt_cache_key", `String key ]
;;

let provider_routing_fields (config : Provider_config.t) =
  let slugs name = function
    | [] -> []
    | slugs -> [ name, `List (List.map (fun slug -> `String slug) slugs) ]
  in
  if not (Provider_config.supports_provider_routing_filter config)
  then []
  else (
    match slugs "only" config.provider_only @ slugs "ignore" config.provider_ignore with
    | [] -> []
    | _ :: _ as filter -> [ "provider", `Assoc filter ])
;;

let image_output_fields (config : Provider_config.t) (caps : Capabilities.capabilities) =
  match config.output_media, caps.image_output with
  | Some options, In_turn_openai_chat_modalities ->
    List.iter
      (fun field ->
         warn_capability_drop ~model_id:config.model_id ~field:("output_media." ^ field))
      (Provider_config.unsupported_image_generation_options
         ~contract:Capabilities.In_turn_openai_chat_modalities
         options);
    let setting name = function
      | Some value when not (Api_common.string_is_blank value) ->
        [ name, `String (String.trim value) ]
      | Some _ | None -> []
    in
    (match setting "aspect_ratio" options.aspect_ratio @ setting "image_size" options.size with
     | [] -> []
     | _ :: _ as settings -> [ "image_config", `Assoc settings ])
    @ [ "modalities", `List [ `String "image"; `String "text" ] ]
  | ( Some _
    , ( No_image_output
      | In_turn_gemini_modalities
      | In_turn_openai_responses_tool
      | In_turn_codex_item
      | In_turn_acp_chunk
      | Endpoint_images_api _ ) )
  | None, _ -> []
;;

(** Build the Openai Chat Completions request tree from {!Provider_config.t}.
    {!Complete_common} writes its bytes once; {!Backend_glm} edits the tree
    first. *)
let build_request_artifact
      ?(stream = false)
      ~(config : Provider_config.t)
      ~(messages : message list)
      ?(tools : Yojson.Safe.t list = [])
      ()
  =
  let tools = effective_tools config tools in
  let dialect = Reasoning_dialect.for_provider_config config in
  let caps = Input_budget.capabilities_of_config config in
  let output_token_receipt =
    output_token_receipt
      ~envelope:(Provider_http_codec.output_token_envelope Provider_http_codec.openai_chat)
      config
  in
  let history, rows =
    history_of_messages
      ~stream
      ~tools_present:(not (List.is_empty tools))
      config
      caps
      messages
  in
  let messages, cache_fields = cached_messages config caps history in
  (* Each step below may refuse the request, so they run in this order rather
     than inside the list. *)
  let sampling = sampling_fields dialect config caps in
  let reasoning_control = reasoning_control_fields dialect config in
  let tool_choice = tool_choice_fields config in
  let tools = tools_fields config caps tools in
  let seed = seed_fields config caps in
  let body =
    List.concat
      [ image_output_fields config caps
      ; provider_routing_fields config
      ; cache_fields
      ; cache_session_fields config
      ; seed
      ; stream_fields ~stream config
      ; response_format_fields config
      ; tools
      ; tool_choice
      ; reasoning_control
      ; sampling
      ; [ "model", `String config.model_id; "messages", `List messages ]
      ; output_budget_fields caps output_token_receipt
      ]
  in
  Request_artifact_internal.create ~payload:{ json = `Assoc body; rows } ~output_token_receipt
;;

let build_request_assoc ?stream ~config ~messages ?tools () =
  build_request_artifact ?stream ~config ~messages ?tools () |> request_json
;;

let build_request ?stream ~config ~messages ?tools () =
  build_request_artifact ?stream ~config ~messages ?tools () |> request_payload
;;
