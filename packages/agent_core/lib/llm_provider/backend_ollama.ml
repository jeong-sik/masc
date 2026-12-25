(** Ollama native API request building and response parsing.

    Uses [/api/chat] endpoint with [think] parameter for thinking control
    except token-controlled models whose documented thinking control is
    chat-template based,
    and [options] object for sampling parameters.

    @since 0.113.0 *)

open Types

type request_artifact = Yojson.Safe.t Request_artifact_internal.t

let request_json = Request_artifact_internal.payload
let request_payload artifact = Yojson.Safe.to_string (request_json artifact)
let request_output_token_receipt = Request_artifact_internal.output_token_receipt
open Result.Syntax

(* ── Request building ────────────────────────────────── *)

(** Build Ollama native [/api/chat] request body.
    Key differences from Openai compat:
    - [think] parameter (boolean) instead of [chat_template_kwargs], except
      token-controlled models where thinking is triggered by a catalog-declared
      token in the system prompt
    - Sampling params go inside [options] object
    - [num_predict] instead of [max_tokens]
    - No [tool_choice] support *)
(* The reasoning blocks this codec puts on the wire, and the ones it
   drops. Separated from [build_request] so a caller that must size a
   request before building it gets the same answer the wire will give;
   the diagnostic [observe] stays at the call site, which keeps this a
   function of its arguments. *)
let project_history ?(tools_present = false) config messages =
  Reasoning_history_projection.project_for_provider_config
    ~tools_present
    ~assistant_has_payload:(fun content -> content <> [])
    ~reasoning_block_supported:(function
      | Thinking _ -> true
      | ReasoningDetails _
      | RedactedThinking _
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

let build_request_artifact_result
      ?(stream = false)
      ~(config : Provider_config.t)
      ~(messages : message list)
      ?(tools : Yojson.Safe.t list = [])
      ()
  =
  let think_requested = Option.value config.enable_thinking ~default:false in
  let* () =
    Provider_config.validate_reasoning_effort_request config
    |> Result.map_error (Printf.sprintf "Backend_ollama.reasoning_effort: %s")
  in
  let caps =
    match Provider_config.capabilities_for_config_model config with
    | Some c -> c
    | None -> Capabilities.ollama_capabilities
  in
  let output_token_receipt =
    Backend_openai_request.output_token_receipt
      ~envelope:(Provider_http_codec.output_token_envelope Provider_http_codec.ollama_chat)
      config
  in
  (* The chat-template token injection is shared with the OpenAI-compat request
     builder ([Backend_openai_serialize]) so the same catalog row cannot be
     handled asymmetrically (agent-core boundary). The token is carried by
     [Chat_template_token] in the resolved capabilities (fail-closed at
     catalog load), so there is no per-request token lookup that could
     be missing. *)
  let chat_template_token_thinking =
    Backend_openai_serialize.chat_template_thinking_active
      ~thinking_requested:think_requested
      ~caps
  in
  let system_prompt =
    Backend_openai_serialize.system_prompt_with_thinking_token
      ~thinking_requested:think_requested
      ~config
      ~caps
  in
  let* control_lowering =
    Message_origin_lowering.policy_for_provider_config config
    |> Result.map_error (fun error ->
         "Backend_ollama.build_request: " ^ Message_origin_lowering.error_to_string error)
  in
  let* projection =
    project_history ~tools_present:(tools <> []) config messages
    |> Result.map_error (fun error ->
         "Backend_ollama.build_request: "
         ^ Reasoning_history_projection.error_to_string error)
  in
  Reasoning_history_projection.observe ~component:"backend_ollama" ~stream projection;
  let* raw_provider_messages =
    Backend_openai_serialize.ollama_messages_of_history
      ~control_lowering
      ~modality_priority:caps.modality_priority
      ~supports_image_input:caps.supports_image_input
      ~supports_document_input:caps.supports_document_input
      projection.messages
    |> Result.map_error (fun error -> "Backend_ollama.build_request: " ^ error)
  in
  let* provider_messages =
    Message_origin_lowering.prepend_system_prompt
      control_lowering
      ~system_prompt
      raw_provider_messages
    |> Result.map_error (fun error ->
         "Backend_ollama.build_request: " ^ Message_origin_lowering.error_to_string error)
  in
  let body = [ "model", `String config.model_id; "messages", `List provider_messages ] in
  (* Emit native thinking control only when the caller supplied it. Some
     token-controlled models are the exception: current Ollama rejects
     [think:true] even though the model's documented control is a
     chat-template token. For those catalog-declared rows we inject the token
     into the system turn and omit the top-level [think] field so Ollama returns
     [message.thinking] instead of failing the request.
     Per official Ollama thinking docs (https://docs.ollama.com/capabilities/thinking),
     [/api/chat] [think] accepts a boolean OR an effort level string
     (["low"] | ["medium"] | ["high"]) for models such as gpt-oss. *)
  let* body =
    if chat_template_token_thinking
    then Ok body
    else (
      match config.enable_thinking, config.reasoning_effort with
      | Some false, _ -> Ok (("think", `Bool false) :: body)
      | (Some true | None), Some ((Reasoning_effort.Low | Medium | High) as effort) ->
        Ok (("think", `String (Reasoning_effort.to_string effort)) :: body)
      | (Some true | None), Some Reasoning_effort.None_ -> Ok (("think", `Bool false) :: body)
      | (Some true | None), Some ((Minimal | XHigh | Max | Ultra) as other) ->
        Error
          (Printf.sprintf
             "Backend_ollama.build_request: unsupported Ollama think effort %S \
              (expected low|medium|high|none)"
             (Reasoning_effort.to_string other))
      | Some true, None -> Ok (("think", `Bool true) :: body)
      | None, None -> Ok body)
  in
  (* Ollama defaults to stream=true, so always send explicit value *)
  let body = ("stream", `Bool stream) :: body in
  (* Ollama accepts [keep_alive] as either integer seconds or a duration
     string. Preserve caller omission; in particular, permanent residency is
     an operator policy and is never injected by agent core. Explicit integer
     values such as [-1] must use the JSON integer wire form because Ollama
     parses string values as durations. *)
  let body =
    match config.keep_alive with
    | None -> body
    | Some value ->
      let keep_alive_json : Yojson.Safe.t =
        match int_of_string_opt value with
        | Some seconds -> `Int seconds
        | None -> `String value
      in
      ("keep_alive", keep_alive_json) :: body
  in
  let body =
    match config.response_format with
    | Types.JsonSchema schema -> ("format", Types.json_schema_domain schema) :: body
    | Types.JsonMode -> ("format", `String "json") :: body
    | Types.Off -> body
  in
  let body =
    match tools with
    | [] -> body
    | ts ->
      (* The native /api/chat wire has no parallel-disable field (unlike
         OpenAI [parallel_tool_calls] or Anthropic
         [tool_choice.disable_parallel_tool_use]), so an effective disable
         request cannot be honored — surface the drop instead of ignoring
         it silently, mirroring the Gemini backend. *)
      if
        Capabilities.effective_disable_parallel_tool_use
          ~caller_disabled:config.disable_parallel_tool_use
          ~supports_parallel_tool_calls:caps.supports_parallel_tool_calls
          ~tools_present:true
      then
        Backend_openai.warn_capability_drop
          ~model_id:config.model_id
          ~field:"disable_parallel_tool_use";
      ("tools", `List (List.map Backend_openai_serialize.build_openai_tool_json ts))
      :: body
  in
  (* Sampling parameters go inside Ollama's "options" object.

     top_k / min_p are now capability-gated — not because native
     Ollama rejects them (its Options struct has both, llama.cpp
     samplers support them), but to mirror the #830/#831 contract
     across every AGENT_CORE serializer so a future capability record that
     lowers either flag actually takes effect everywhere in the
     request-build pipeline.

     For the default ollama_capabilities (inherited from
     openai_compat_chat_extended_capabilities) both flags are true, so
     behaviour is byte-identical for the common path. The gate only
     fires when an operator explicitly sets [supports_min_p = false]
     or [supports_top_k = false] for a specific Ollama variant — at
     which point the one-shot WARN from Backend_openai also fires. *)
  let options = ref [] in
  (* Shared budget policy (caller override clamped to catalog ceiling,
     omitted when both are unknown) — Ollama's [num_predict] is optional,
     and omission lets the server apply the model's own limit. Previously
     this arm bypassed the capability catalog and invented 16384. *)
  (match Types.output_token_receipt_effective output_token_receipt with
   | Some mt -> options := ("num_predict", `Int mt) :: !options
   | None -> ());
  (match config.temperature with
   | Some t -> options := ("temperature", `Float t) :: !options
   | None -> ());
  (match config.top_p with
   | Some p -> options := ("top_p", `Float p) :: !options
   | None -> ());
  (match config.top_k with
   | Some k when caps.supports_top_k -> options := ("top_k", `Int k) :: !options
   | Some _ ->
     Backend_openai.warn_capability_drop ~model_id:config.model_id ~field:"top_k"
   | None -> ());
  (match config.min_p with
   | Some p when caps.supports_min_p -> options := ("min_p", `Float p) :: !options
   | Some _ ->
     Backend_openai.warn_capability_drop ~model_id:config.model_id ~field:"min_p"
   | None -> ());
  (* repeat_penalty / repeat_last_n are native Ollama options, not
     capability-gated: every model served over /api/chat accepts them, and the
     server applies its own default when they are absent. They exist because a
     reasoning model can restate the same thought until the turn ends, and
     raising the cost of tokens already in the window is Ollama's own control
     for that. [repeat_last_n = -1] means the whole context, [0] disables. *)
  (match config.repeat_penalty with
   | Some p -> options := ("repeat_penalty", `Float p) :: !options
   | None -> ());
  (match config.repeat_last_n with
   | Some n -> options := ("repeat_last_n", `Int n) :: !options
   | None -> ());
  let* () =
    match caps.supports_seed, config.seed with
    | true, Some seed ->
      options := ("seed", `Int seed) :: !options;
      Ok ()
    | false, Some _ ->
      Error
        (Printf.sprintf
           "Backend_ollama.build_request: model %S does not support seed"
           config.model_id)
    | true, None | false, None -> Ok ()
  in
  (* num_ctx: per-request KV cache allocation in tokens. Honored by Ollama
     only. [None] omits the field so Ollama uses its own default. Invalid
     explicit values fail at the request boundary instead of disappearing. *)
  let* () =
    match config.num_ctx with
    | Some n when n > 0 ->
      options := ("num_ctx", `Int n) :: !options;
      Ok ()
    | Some n ->
      Error
        (Printf.sprintf "Backend_ollama.build_request: num_ctx must be positive, got %d" n)
    | None -> Ok ()
  in
  let body = ("options", `Assoc !options) :: body in
  Ok
    (Request_artifact_internal.create
       ~payload:(`Assoc body)
       ~output_token_receipt)
;;

let build_request_artifact ?stream ~config ~messages ?tools () =
  match build_request_artifact_result ?stream ~config ~messages ?tools () with
  | Ok artifact -> artifact
  | Error reason -> invalid_arg reason
;;

let build_request ?stream ~config ~messages ?tools () =
  build_request_artifact ?stream ~config ~messages ?tools () |> request_payload
;;

(* ── Response parsing ────────────────────────────────── *)

(* What the [arguments] field of one call carries. Native Ollama sends an
   object; some servers send the object as JSON text. Any other JSON value, or
   text that is not one JSON object, is the model's argument text that cannot
   run: the call is kept as unreadable and the rest of the response stands. *)
type ollama_tool_arguments =
  | Object_arguments of Yojson.Safe.t
  | Unreadable_arguments of
      { text : string
      ; problem : Tool_call_input.parse_error
      }

let parse_ollama_tool_arguments ~tool_index json =
  match json with
  | `Assoc _ as input -> Ok (Object_arguments input)
  | `String s when not (Api_common.string_is_blank s) ->
    (match Tool_call_input.parse_object s with
     | Ok (input, _dropped) -> Ok (Object_arguments input)
     | Error problem -> Ok (Unreadable_arguments { text = s; problem }))
  | `Null | `String _ ->
    Error
      (Printf.sprintf "malformed_ollama_tool_call:index:%d:missing_arguments" tool_index)
  | (`List _ | `Int _ | `Intlit _ | `Float _ | `Bool _) as value ->
    Ok
      (Unreadable_arguments
         { text = Yojson.Safe.to_string value; problem = Tool_call_input.Not_object })
;;

let parse_ollama_tool_call ~tool_index tc =
  let open Yojson.Safe.Util in
  match tc with
  | `Assoc _ ->
    let* fn =
      match tc |> member "function" with
      | `Assoc _ as fn -> Ok fn
      | `Null | `List _ | `String _ | `Int _ | `Intlit _ | `Float _ | `Bool _ ->
        Error
          (Printf.sprintf "malformed_ollama_tool_call:index:%d:missing_function" tool_index)
    in
    let* name =
      match fn |> member "name" |> to_string_option with
      | Some name when not (Api_common.string_is_blank name) -> Ok name
      | Some _ | None ->
        Error (Printf.sprintf "malformed_ollama_tool_call:index:%d:missing_name" tool_index)
    in
    let* arguments = parse_ollama_tool_arguments ~tool_index (fn |> member "arguments") in
    let id =
      match tc |> member "id" |> to_string_option with
      | Some id when not (Api_common.string_is_blank id) -> id
      | Some _ | None -> Api_common.fresh_tool_use_id ()
    in
    (match arguments with
     | Object_arguments input -> Ok (Either.Left (ToolUse { id; name; input }))
     | Unreadable_arguments { text; problem } ->
       Ok
         (Either.Right
            ({ tool_use_id = id
             ; tool_name = name
             ; tool_use_ordinal = tool_index
             ; arguments = text
             ; arguments_problem = problem
             ; arguments_assembly = None
             }
             : Types.unreadable_tool_use)))
  | `Null | `List _ | `String _ | `Int _ | `Intlit _ | `Float _ | `Bool _ ->
    Error (Printf.sprintf "malformed_ollama_tool_call:index:%d:not_object" tool_index)
;;

let parse_ollama_tool_calls = function
  | `Null -> Ok ([], [])
  | `List calls ->
    let rec loop readable unreadable index = function
      | [] -> Ok (List.rev readable, List.rev unreadable)
      | tc :: rest ->
        (match parse_ollama_tool_call ~tool_index:index tc with
         | Ok (Either.Left tool_call) ->
           loop (tool_call :: readable) unreadable (index + 1) rest
         | Ok (Either.Right call) -> loop readable (call :: unreadable) (index + 1) rest
         | Error _ as error -> error)
    in
    loop [] [] 0 calls
  | `Assoc _ | `String _ | `Int _ | `Intlit _ | `Float _ | `Bool _ ->
    Error "malformed_ollama_tool_calls:not_list"
;;

type response_error =
  | Unfinished_response
  | Malformed_response of string
  | Provider_error of { detail : string; error_type : string option }

let response_error_message = function
  | Unfinished_response -> "incomplete_ollama_response:done_false"
  | Malformed_response detail | Provider_error { detail; _ } -> detail
;;

let parse_finished_response ~content_inline_reasoning json =
  let open Yojson.Safe.Util in
  let message = json |> member "message" in
  let* text_content, tool_blocks, unreadable_tool_uses, thinking_blocks =
    match message with
    | `Assoc _ ->
      let* txt =
        match message |> member "content" with
        | `String s -> Ok s
        | `Null -> Ok ""
        | `Assoc _ | `List _ | `Int _ | `Intlit _ | `Float _ | `Bool _ ->
          Error "malformed_ollama_message:content_not_string"
      in
      let* tools, unreadable = parse_ollama_tool_calls (message |> member "tool_calls") in
      if List.length tools > 1
      then
        Diag.debug
          "backend_ollama"
          "parsed %d Ollama tool_calls from one assistant response"
          (List.length tools);
      let* thinking =
        match message |> member "thinking" with
        | `String s when not (Api_common.string_is_blank s) ->
          Ok [ Thinking { signature = None; content = s } ]
        | `String _ | `Null -> Ok []
        | `Assoc _ | `List _ | `Int _ | `Intlit _ | `Float _ | `Bool _ ->
          Error "malformed_ollama_message:thinking_not_string"
      in
      Ok (txt, tools, unreadable, thinking)
    | `Null -> Error "malformed_ollama_response:missing_message"
    | `List _ | `String _ | `Int _ | `Intlit _ | `Float _ | `Bool _ ->
      Error "malformed_ollama_response:message_not_object"
  in
  let* done_reason =
    match json |> member "done_reason" |> to_string_option with
    | Some done_reason -> Ok done_reason
    | None -> Error "malformed_ollama_response:missing_done_reason"
  in
  let stop_reason =
    Stop_reason_wire.of_finish
      (Stop_reason_wire.wire_finish_of_string done_reason)
      ~has_tool_blocks:(tool_blocks <> [] || unreadable_tool_uses <> [])
  in
  (* A call the length limit cut off is unfinished, not unreadable: telling
     the model its arguments were not one JSON object would be false, so it
     is dropped. The stop reason still says the response was cut. *)
  let unreadable_tool_uses =
    if stop_reason = MaxTokens then [] else unreadable_tool_uses
  in
  let usage, timings = Ollama_wire.response_measurements json in
  let reported_cache_read = Option.bind timings (fun (t : Types.inference_timings) -> t.cache_n) in
  let telemetry =
    Some { Types.default_inference_telemetry with timings; provider_kind = Some Provider_kind.Ollama }
  in
  let model = Cli_common_json.member_str "model" json in
  Ok
    { id = json |> member "model" |> to_string_option |> Option.value ~default:"ollama"
    ; model
    ; unreadable_tool_uses
    ; stop_reason
    ; content =
        thinking_blocks
        @ (match content_inline_reasoning with
           | Capabilities.No_content_inline_reasoning | Capabilities.Content_chunks ->
               if Api_common.string_is_blank text_content then [] else [ Text text_content ]
           | Capabilities.Think_tags | Capabilities.Think_tags_with_chat_replay ->
               let split = Inline_reasoning_split.create () in
               let head = Inline_reasoning_split.feed_segments split text_content in
               let tail = Inline_reasoning_split.flush_segments split in
               let pieces = head @ tail in
               List.map (function
                 | Inline_reasoning_split.Text text -> Text text
                 | Inline_reasoning_split.Reasoning content -> Thinking { signature = None; content }) pieces)
        @ tool_blocks
    ; usage
    ; telemetry =
        Some
          (Types.with_reported_cache_usage
             ~cache_creation_input_tokens:None
             ~cache_read_input_tokens:reported_cache_read
             (Some (Types.with_reported_model ~model telemetry)))
    }
;;

let parse_ollama_response_with_json
      ?(content_inline_reasoning = Capabilities.No_content_inline_reasoning) body =
  let open Yojson.Safe.Util in
  let malformed detail = Malformed_response detail in
  let* json = Json_util.from_string_bounded body |> Result.map_error malformed in
  try
    match json with
    | `Assoc fields ->
      (match member "error" json with
       | `String detail -> Error (Provider_error { detail; error_type = None })
       | `Assoc _ as error ->
         let error_type =
           match member "type" error with
           | `String label -> Some label
           | `Null | `Assoc _ | `List _ | `Int _ | `Intlit _ | `Float _ | `Bool _ -> None
         in
         Error (Provider_error { detail = Yojson.Safe.to_string error; error_type })
       | `List _ | `Int _ | `Intlit _ | `Float _ | `Bool _ ->
         Error (malformed "malformed_ollama_error:not_string_or_object")
       | `Null ->
         let* phase = Ollama_wire.generation_state fields |> Result.map_error malformed in
         (match phase with
          | Ollama_wire.Generating -> Error Unfinished_response
          | Finished ->
            parse_finished_response ~content_inline_reasoning json
            |> Result.map (fun response -> json, response)
            |> Result.map_error malformed))
    | `List _ | `String _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null ->
      Error (malformed "malformed_ollama_response:not_object")
  with
  | Type_error (detail, _) | Undefined (detail, _) -> Error (malformed detail)
;;

let parse_ollama_response_result ?content_inline_reasoning body =
  parse_ollama_response_with_json ?content_inline_reasoning body |> Result.map snd
;;

let parse_ollama_response ?content_inline_reasoning body =
  parse_ollama_response_result ?content_inline_reasoning body |> Result.map_error response_error_message
;;

(* ── Inline tests ────────────────────────────────── *)
