(** Internal helpers shared between sync and streaming completion paths.

    Extracted from {!Complete} to keep the main module focused on
    HTTP request/response orchestration.

    @since 0.205.9 *)

type capability_source = Provider_config.capability_source =
  | Model_capability
  | Provider_default_capability

let capability_source_to_string = function
  | Model_capability -> "model"
  | Provider_default_capability -> "provider_default"
;;

let resolve_capabilities_for_config = Provider_config.resolve_request_capabilities

let warn_on_drift_observation source = function
  | Capabilities.Thinking_returned_but_declared_unsupported ->
    (match source with
     | Model_capability -> true
     | Provider_default_capability -> false)
  | Capabilities.Usage_missing_but_declared
  | Capabilities.Tools_used_but_declared_unsupported
  | Capabilities.Stop_tool_use_but_declared_unsupported -> true
;;

let partition_drift_observations source observations =
  List.partition (warn_on_drift_observation source) observations
;;

let capability_observation_payload
      ~(event : string)
      ~(confidence : string)
      ~(source : capability_source)
      ~(config : Provider_config.t)
      observations
  =
  `Assoc
    [ "event", `String event
    ; "model", `String config.model_id
    ; "provider", `String (Provider_config.show_provider_kind config.kind)
    ; "capability_source", `String (capability_source_to_string source)
    ; "confidence", `String confidence
    ; ( "observations"
      , `List
          (List.map
             (fun observation ->
                `String (Capabilities.show_drift_observation observation))
             observations) )
    ]
  |> Yojson.Safe.to_string
;;

let emit_capability_observations ~config ~source observations =
  let warn_observations, info_observations =
    partition_drift_observations source observations
  in
  (match warn_observations with
   | [] -> ()
   | observations ->
     Diag.warn
       "complete"
       "%s"
       (capability_observation_payload
          ~event:"capability_drift"
          ~confidence:"high"
          ~source
          ~config
          observations));
  match info_observations with
  | [] -> ()
  | observations ->
    Diag.info
      "complete"
      "%s"
      (capability_observation_payload
         ~event:"capability_observation"
         ~confidence:"low"
         ~source
         ~config
         observations)
;;

type latency_counter =
  | Unknown_latency
  | Monotonic_latency of Mtime_clock.counter
  | Eio_clock_latency :
      { clock : 'a Eio.Time.clock
      ; started_s : float
      }
      -> latency_counter

let ns_per_ms = 1_000_000.0
let measured_ms value =
  match Metrics.Duration.of_ms value with
  | Ok _ -> Some value
  | Error _ -> None
;;

let start_latency_counter ?clock () =
  match clock with
  | Some clock -> Eio_clock_latency { clock; started_s = Eio.Time.now clock }
  | None ->
    (match Mtime_clock.counter () with
     | counter -> Monotonic_latency counter
     (* What the clock raises when the platform cannot answer. *)
     | exception Sys_error detail ->
       Diag.warn "complete" "monotonic latency clock unavailable: %s" detail;
       Unknown_latency)
;;

let latency_ms_float = function
  | Unknown_latency -> None
  | Monotonic_latency counter ->
    measured_ms (Mtime.Span.to_float_ns (Mtime_clock.count counter) /. ns_per_ms)
  | Eio_clock_latency { clock; started_s } ->
    measured_ms ((Eio.Time.now clock -. started_s) *. 1000.)
;;

let round_latency_ms ms =
  let rounded = Float.round ms in
  (* The negative limit is exactly representable as a float. Converting
     [Int.max_int] to a float may round up to the excluded endpoint. *)
  if rounded < -.float_of_int Int.min_int then Some (int_of_float rounded) else None
;;

let latency_ms_int counter = Option.bind (latency_ms_float counter) round_latency_ms

let has_no_output ({ content; unreadable_tool_uses; _ } : Types.api_response) =
  match content, unreadable_tool_uses with
  | [], [] -> true
  | _ :: _, _ | [], _ :: _ -> false
;;

(** Preserve authoritative policy/truncation outcomes at completion consumption
    boundaries even when they carry no content. Other empty turns fail closed
    with their typed stop reason for the existing retry/overflow classifier.
    A response whose only tool calls could not be read is not empty: the model
    made those calls, and the pipeline answers them. *)
let ensure_nonempty_completion
      (result : (Types.api_response, Http_error.http_error) result)
  =
  match result with
  | Ok ({ stop_reason; _ } as response : Types.api_response) when has_no_output response ->
    (match stop_reason with
     | Refusal | MaxTokens | ContentFilter | RepetitionTruncation -> result
     | EndTurn | StopToolUse | StopSequence | ContextWindowExceeded
     | PauseTurn | Compaction | UnmatchedToolCalls | Unknown _ ->
       Error (Http_error.empty_completion_error ~stop_reason))
  | Ok _ | Error _ -> result
;;

(** Patch {!Types.api_response} telemetry with transport latency and provider
    metadata.
    The JSON parser sets [request_latency_ms = None] because it cannot see the
    transport round-trip time; this function fills [Some ms] when the transport
    measured one and preserves [None] when latency is genuinely unknown. *)
let patch_telemetry
      (resp : Types.api_response)
      ~(config : Provider_config.t)
      ?(ttfrc_ms : float option = None)
      ?(prefill_ms : float option = None)
      ?(reasoning_prefix : Types.Reasoning_prefix.t option = None)
      (latency_ms : int option)
  : Types.api_response
  =
  let pk = Some config.kind in
  (* Display/model-routing fallback is independent of the raw parser's
     [reported_model] observation. Preserve that fact through every patch. *)
  let model = if String.trim resp.model = "" then config.model_id else resp.model in
  let caps, capability_source = resolve_capabilities_for_config config in
  let ctx_window = Provider_config.context_window config in
  let cache_write_lifetime =
    let requested =
      match config.prompt_cache_retention, config.explicit_context_cache_ttl_s with
      | None, None -> Some (Provider_config.cache_write_lifetime config)
      | Some _, _ | None, Some _ -> None
    in
    match resp.telemetry with
    | Some { cache_write_breakdown = Some _ as breakdown; reported_cache_usage; _ } ->
      let total =
        Option.bind reported_cache_usage (fun (usage : Types.reported_cache_usage) ->
          usage.cache_creation_input_tokens)
      in
      (* The price bucket spans different wire durations. A fixed
         30-minute OpenAI write must never inherit a provider default. *)
      let default_bucket : Types.cache_write_lifetime option =
        match Provider_http_codec.of_config config with
        | Anthropic_messages -> Some Provider_default
        | Openai_chat | Openai_responses | Glm_chat | Gemini_generate_content | Ollama_chat -> None
      in
      Types.single_cache_write_lifetime ~total ~requested ~default_bucket breakdown
    | Some { cache_write_lifetime = Some _ as reported; _ } -> reported
    | Some { cache_write_lifetime = None; _ } | None -> requested
  in
  let cache_default_ttl =
    match cache_write_lifetime with
    | Some Types.Provider_default -> Provider_config.bound_cache_default_ttl config
    | Some Types.One_hour | None -> None
  in
  let canonical = Some config.model_id in
  let reasoning_source =
    match Reasoning_dialect.reasoning_source_for_provider_config config with
    | Ok source -> Some source
    | Error detail ->
      invalid_arg ("Complete_common.patch_telemetry: invalid reasoning source: " ^ detail)
  in
  let telemetry =
    match resp.telemetry with
    | Some t ->
      Some
        { t with
          Types.request_latency_ms = latency_ms
        ; provider_kind = pk
        ; canonical_model_id = canonical
        ; reasoning_source
        ; reasoning_prefix
        ; effective_context_window = ctx_window
        ; cache_write_lifetime
        ; cache_default_ttl
        ; ttfrc_ms =
            (match ttfrc_ms with
             | Some _ as v -> v
             | None -> t.ttfrc_ms)
        ; prefill_ms =
            (match prefill_ms with
             | Some _ as v -> v
             | None -> t.prefill_ms)
        }
    | None ->
      Some
        { Types.default_inference_telemetry with
          request_latency_ms = latency_ms
        ; provider_kind = pk
        ; canonical_model_id = canonical
        ; reasoning_source
        ; reasoning_prefix
        ; effective_context_window = ctx_window
        ; cache_write_lifetime
        ; cache_default_ttl
        ; ttfrc_ms
        ; prefill_ms
        }
  in
  let patched = { resp with model; telemetry } in
  (* S01: Structured drift detection — compare actual response behavior
     against declared capabilities. Emits structured JSON so downstream
     observability can alert on silent capability regressions. *)
  (match Capabilities.detect_drift caps patched with
   | [] -> ()
   | observations ->
     emit_capability_observations ~config ~source:capability_source observations);
  patched
;;

let tool_use_count (content : Types.content_block list) =
  List.fold_left
    (fun acc block ->
       match block with
       | Types.ToolUse _ -> acc + 1
       | Text _
       | Thinking _
       | ReasoningDetails _
       | RedactedThinking _
       | ToolResult _
       | ToolReference _
       | Image _
       | Document _
       | Audio _ -> acc)
    0
    content
;;

let emit_tool_call_metrics (metrics : Metrics.t) ~provider ~model_id resp =
  match tool_use_count resp.Types.content with
  | 0 -> ()
  | count -> Metrics.deliver (fun () -> metrics.on_tool_calls ~provider ~model_id ~count)
;;

let emit_token_usage_metrics
      (metrics : Metrics.t)
      ~request_stream
      ~provider
      ~model_id
      (resp : Types.api_response)
  =
  let reported = Types.reported_tokens resp in
  match reported.reported_input_tokens, reported.reported_output_tokens with
  | None, None -> ()
  | input_tokens, output_tokens ->
    Metrics.report_token_usage
      ?response_model:(Types.usage_model_id resp)
      ~request_stream
      metrics
      ~provider
      ~model_id
      ~input_tokens
      ~output_tokens
;;

let max_response_bytes (config : Provider_config.t) =
  let caps, _ = Provider_config.resolve_request_capabilities config in
  if Option.is_some config.output_media || Capabilities.supports_image_output caps
  then Api_common.max_image_response_body
  else Api_common.max_response_body
;;

let content_inline_reasoning config =
  match Provider_config.capabilities_for_config_model config with
  | Some caps -> caps.Capabilities.content_inline_reasoning
  | None -> Capabilities.No_content_inline_reasoning
;;

(* Agent Core contract (capability axis) — fail loud when an explicit thinking-control
   request cannot be satisfied by the resolved typed capability contract.

   [No_thinking_control] and [supports_reasoning] are intentionally interpreted
   together, never as independent guesses:
   - [supports_reasoning = true] + [No_thinking_control] is the existing
     declared inherent/default-on contract. Explicit enable is already
     satisfied, while explicit disable is impossible. A preserve-history
     field does not establish that this endpoint/model can disable thinking.
   - [supports_reasoning = false] + [No_thinking_control] has neither an
     encodable toggle nor a declared inherent-thinking contract. Explicit
     enable must therefore be rejected instead of disappearing from the wire.
   - a concrete [thinking_control_format] is accepted only when the selected
     OpenAI-compatible serializer can emit the corresponding activation field.
     A categorical [Reasoning_effort] dialect therefore also requires an
     explicit effort value; merely naming the dialect emits no wire control.
     [Reasoning_effort_default_on] additionally declares that omitted depth
     already reasons; its distinct receipt satisfies enable without inventing
     an effort value or claiming that a field was encoded.
     [Reasoning_enabled] carries either explicit boolean without an effort;
     an omitted toggle leaves the provider default unspecified.

   Absence remains absence: [enable_thinking = None] never invents a policy.
   Explicit disable on a non-reasoning model remains a satisfied no-op, except
   on a [Reasoning_effort] row: that wire has no toggle besides the effort, so
   the disable travels as [reasoning_effort = "none"] and the effort ladder
   ([Provider_config.validate_reasoning_effort_request_typed]) decides whether
   the row can carry it. *)
type thinking_control_request_rejection =
  | Enable_not_declared
  | Enable_not_encodable
  | Disable_not_encodable
  | Disable_outside_effort_ladder of
      { accepted : Reasoning_effort.t list option
        (** the row's declared ladder, or [None] when it declares none *)
      }
      (** the row can express a thinking state, but not the off one: its wire
          carries the disable as the effort [none] and the ladder does not
          accept that value *)
  | Request_control_invalid of Reasoning_dialect.request_control_rejection

let openai_compat_request_control_artifact
      ~(caps : Capabilities.capabilities)
      (config : Provider_config.t)
  =
  let dialect = Reasoning_dialect.of_capabilities caps in
  let build request_wire =
    Reasoning_dialect.request_control_fields
      request_wire
      dialect
      ~enable_thinking:config.enable_thinking
      ~preserve_thinking:config.preserve_thinking
      ~reasoning_effort:config.reasoning_effort
      ()
  in
  match Provider_http_codec.of_config config with
  | Provider_http_codec.Openai_chat -> Some (build Reasoning_dialect.Chat_completions)
  | Provider_http_codec.Openai_responses -> Some (build Reasoning_dialect.Responses)
  | Provider_http_codec.Anthropic_messages
  | Provider_http_codec.Ollama_chat
  | Provider_http_codec.Gemini_generate_content
  | Provider_http_codec.Glm_chat -> None
;;

let thinking_control_request_rejection
      ?anthropic_thinking_control
      ~(caps : Capabilities.capabilities)
      (config : Provider_config.t)
  =
  match config.enable_thinking, caps.thinking_control_format with
  | None, _ -> None
  | Some true, thinking_control_format ->
    (match config.kind with
     | Provider_config.OpenAI_compat ->
       (match openai_compat_request_control_artifact ~caps config with
        | None -> Some Enable_not_encodable
        | Some (Error rejection) -> Some (Request_control_invalid rejection)
        | Some (Ok artifact) ->
          (match artifact.Reasoning_dialect.explicit_enable_receipt with
           | Reasoning_dialect.Explicit_enable_encoded _
           | Reasoning_dialect.Explicit_enable_satisfied_by_default -> None
           | Reasoning_dialect.Explicit_enable_not_requested -> Some Enable_not_encodable
           | Reasoning_dialect.Explicit_enable_not_encoded ->
             (match thinking_control_format, caps.supports_reasoning with
              | Capabilities.No_thinking_control, true -> None
              | Capabilities.No_thinking_control, false -> Some Enable_not_declared
              | ( ( Capabilities.Thinking_object
                  | Capabilities.Thinking_object_adaptive
                  | Capabilities.Thinking_object_only
                  | Capabilities.Chat_template_kwargs
                  | Capabilities.Chat_template_token _
                  | Capabilities.Ollama_think
                  | Capabilities.Reasoning_effort
                  | Capabilities.Reasoning_effort_default_on
                  | Capabilities.Reasoning_enabled )
                , (false | true) ) -> Some Enable_not_encodable)))
     | Provider_config.Anthropic
     | Provider_config.Kimi
     | Provider_config.Ollama
     | Provider_config.Gemini
     | Provider_config.Glm -> None)
  | Some false, _ ->
    let disable_not_encodable =
      match config.kind with
      | Provider_config.Anthropic ->
        (match anthropic_thinking_control with
         | Some Capabilities.Anthropic_always_adaptive -> true
         | Some
             ( Capabilities.Anthropic_adaptive_default
             | Capabilities.Anthropic_adaptive_disabled_through_high
             | Capabilities.Anthropic_adaptive_between_tools ) -> false
         | None ->
           caps.supports_reasoning
           && caps.thinking_control_format = Capabilities.No_thinking_control)
      | Provider_config.Kimi
      | Provider_config.OpenAI_compat
      | Provider_config.Ollama
      | Provider_config.Gemini
      | Provider_config.Glm ->
        caps.supports_reasoning
        && caps.thinking_control_format = Capabilities.No_thinking_control
    in
    if disable_not_encodable
    then Some Disable_not_encodable
    else (
      (* The wire that carries a disable as the effort [none] answers whether
         it can carry it in the ladder, not in [thinking_control_format]. Until
         2026-09-18 this arm read the format alone and admitted requests the
         wire builder then refused, so the caller learned at
         [Backend_openai_request] time what this predicate exists to tell it
         beforehand (#36972, the fourth turn lost to that gap after #26787,
         #30701 and #28447). The other three rejections are effort-direction
         faults that stand whatever the toggle says; only the disable one is
         this arm's question. *)
      match caps.Capabilities.thinking_control_format with
      | Capabilities.Reasoning_effort
      | Capabilities.Reasoning_effort_default_on -> (
        match Provider_config.validate_reasoning_effort_request_typed config with
        | Error (Provider_config.Explicit_disable_outside_ladder { accepted; _ }) ->
          Some (Disable_outside_effort_ladder { accepted })
        | Error
            ( Provider_config.Unsupported_reasoning_effort _
            | Provider_config.Undeclared_reasoning_effort_capability _
            | Provider_config.Reasoning_undeclared_on_auto_enabling_wire _ )
        | Ok () -> None)
      | Capabilities.No_thinking_control
      | Capabilities.Thinking_object
      | Capabilities.Thinking_object_adaptive
      | Capabilities.Thinking_object_only
      | Capabilities.Chat_template_kwargs
      | Capabilities.Chat_template_token _
      | Capabilities.Ollama_think
      | Capabilities.Reasoning_enabled -> None)
;;

(* Operator-facing rejection reason for an unsatisfiable thinking-control
   request, or [None] when the request is admissible. Consumed by the Complete
   path ([request_admission]; [validate_all] wraps its reason in a typed
   [Http_error.AcceptRejected]). *)
let thinking_control_request_rejection_reason
      ?anthropic_thinking_control
      (config : Provider_config.t)
  =
  let caps, source = resolve_capabilities_for_config config in
  (* Naming the resolved dialect and where it came from. Without them the
     refusal says only that "the resolved typed dialect cannot encode", so a
     recurrence cannot be told apart from the declaration it was supposed to
     have fixed: on 2026-08-24 this fired 112 times over twenty minutes with
     runtime.toml already carrying the correction, and the logs could not say
     which value the process was actually holding (#26787). *)
  let resolved_dialect =
    Printf.sprintf
      "resolved thinking_control_format=%s from %s"
      (Capability_vocab.canonical_label_of_thinking_control_format
         caps.Capabilities.thinking_control_format)
      (match source with
       | Model_capability -> "the model capability row"
       | Provider_default_capability -> "the provider default")
  in
  match thinking_control_request_rejection ?anthropic_thinking_control ~caps config with
  | None -> None
  | Some Enable_not_declared ->
    Some
      (Printf.sprintf
         "model %S has no typed capability contract that can satisfy \
          enable_thinking=true: thinking_control_format=No_thinking_control and \
          supports_reasoning=false. Declare the model's exact thinking_control_format, \
          or declare supports_reasoning=true only for a model whose inherent/default-on \
          reasoning contract is verified (%s)."
         config.model_id
         resolved_dialect)
  | Some Enable_not_encodable ->
    Some
      (Printf.sprintf
         "model %S declares thinking control, but the resolved typed dialect cannot \
          encode enable_thinking=true on this OpenAI-compatible request path (%s). \
          Use the dialect's explicit control value (for example reasoning_effort), or \
          declare the exact wire dialect for this endpoint."
         config.model_id
         resolved_dialect)
  | Some (Disable_outside_effort_ladder { accepted }) ->
    Some
      (Printf.sprintf
         "model %S carries an explicit thinking disable as reasoning_effort=none, and \
          its accepted efforts are %s. Declare \"none\" in accepted_reasoning_efforts \
          for a row whose wire honours it, or route the work to a model that can be \
          asked to stop thinking (%s)."
         config.model_id
         (match accepted with
          | None -> "undeclared"
          | Some accepted ->
            String.concat ", " (List.map Reasoning_effort.to_string accepted))
         resolved_dialect)
  | Some (Request_control_invalid rejection) ->
    Some (Reasoning_dialect.request_control_rejection_to_message rejection)
  | Some Disable_not_encodable ->
    Some
      (Printf.sprintf
         "model %S is reasoning-capable but its capability record declares \
          thinking_control_format=No_thinking_control: enable_thinking=false cannot be \
          encoded and would be silently dropped, letting the model think freely and \
          corrupt JSON-mode output. Declare a thinking_control_format for this model in \
          models.toml, or route to a model that supports \
          disabling thinking (%s)."
         config.model_id
         resolved_dialect)
;;

let validate_thinking_control_request
      ?anthropic_thinking_control
      (config : Provider_config.t)
  =
  match thinking_control_request_rejection_reason ?anthropic_thinking_control config with
  | None -> Ok ()
  | Some reason -> Error reason
;;

(* An admission bound of zero or less would mean "no request may ever
   dispatch", and a priority run limit of zero or less would never let a
   priority request ahead -- config authoring errors, not throttles. Reject
   them before dispatch instead of letting Slot_scheduler.create raise
   mid-request. *)
let validate_admission_declaration (config : Provider_config.t) =
  let open Result.Syntax in
  let* () =
    if Option.is_some config.generation_authority
       && (Option.is_none config.admission_account
           || not (Provider_config.supports_shared_generation_dispatch
                     ~kind:config.kind ~request_path:config.request_path))
    then Error "shared generation admission requires a named account using native Ollama or OpenAI Responses"
    else Ok ()
  in
  let* () =
    match config.explicit_context_cache_ttl_s with
    | Some ttl_s when ttl_s <= 0 ->
      Error
        (Printf.sprintf
           "explicit_context_cache_ttl_s must be > 0 when declared, got %d"
           ttl_s)
    | Some _ | None -> Ok ()
  in
  match config.max_concurrent_requests, config.admission_priority_run_limit with
  | Some n, _ when n < 1 ->
    Error (Printf.sprintf "max_concurrent_requests must be >= 1 when declared, got %d" n)
  | _, Some limit when limit < 1 ->
    Error
      (Printf.sprintf
         "admission_priority_run_limit must be >= 1 when declared, got %d"
         limit)
  | None, Some limit ->
    Error
      (Printf.sprintf
         "admission_priority_run_limit=%d needs max_concurrent_requests: without \
          it the endpoint has no permit queue to order"
         limit)
  | None, None | Some _, (None | Some _) -> Ok ()
;;

let validate_common (config : Provider_config.t) =
  let open Result.Syntax in
  let* () = Provider_config.validate_request_path config in
  let* () = Provider_config.validate_output_schema_request config in
  let* () = Provider_config.validate_tool_choice_request config in
  Provider_config.validate_reasoning_effort_request config
;;

let accept_rejected result =
  Result.map_error (fun reason -> Http_error.AcceptRejected { reason }) result
;;

let validate_all_with_thinking_control
      ~anthropic_thinking_control
      (config : Provider_config.t)
  =
  accept_rejected
    (let open Result.Syntax in
     let* () = validate_common config in
     let* () = validate_thinking_control_request ?anthropic_thinking_control config in
     validate_admission_declaration config)
;;

(* The toggle's own check says nothing of an effort that comes without one, and
   the body writer raises on an effort its wire has no field for. *)
let validate_request_controls (config : Provider_config.t) =
  let caps, (_ : capability_source) = resolve_capabilities_for_config config in
  match openai_compat_request_control_artifact ~caps config with
  | None | Some (Ok (_ : Reasoning_dialect.request_control_artifact)) -> Ok ()
  | Some (Error rejection) ->
    Error (Reasoning_dialect.request_control_rejection_to_message rejection)
;;

let request_admission (config : Provider_config.t) =
  let open Result.Syntax in
  let* () = validate_common config in
  let* () =
    match config.kind with
    | Provider_config.Anthropic -> Backend_anthropic.validate_nonexact_thinking_controls config
    | Provider_config.OpenAI_compat ->
      let* () = validate_thinking_control_request config in
      validate_request_controls config
    | Provider_config.Kimi
    | Provider_config.Ollama
    | Provider_config.Gemini
    | Provider_config.Glm -> validate_thinking_control_request config
  in
  validate_admission_declaration config
;;

let validate_all (config : Provider_config.t) = accept_rejected (request_admission config)
;;

type anthropic_serialization_policy =
  | Frozen_anthropic_thinking_control of Capabilities.anthropic_thinking_control option
  | Resolve_nonexact_anthropic_thinking_control

(* What this config's serializer will put on the wire, decided by the same
   codec dispatch that decides which serializer runs. Exhaustive over
   [Provider_http_codec.t]: a new codec cannot be added without answering this,
   which is the point — a caller that sizes a request against unprojected
   history charges for bytes the wire drops. *)
let request_tools_present ~(config : Provider_config.t) ~tools =
  let codec = Provider_http_codec.of_config config in
  let effective_tools =
    match codec with
    | Provider_http_codec.Openai_chat | Glm_chat | Openai_responses ->
      Backend_openai_request.effective_tools config tools
    | Anthropic_messages | Ollama_chat | Gemini_generate_content -> tools
  in
  effective_tools <> []
;;

let transmitted_history ?(tools = []) ~(config : Provider_config.t) messages =
  let codec = Provider_http_codec.of_config config in
  let tools_present = request_tools_present ~config ~tools in
  let projected =
    match codec with
    | Provider_http_codec.Anthropic_messages ->
      Backend_anthropic.project_history ~tools_present config messages
    | Provider_http_codec.Ollama_chat -> Backend_ollama.project_history ~tools_present config messages
    | Provider_http_codec.Openai_responses ->
      Backend_openai_responses.project_history ~tools_present config messages
    | Provider_http_codec.Gemini_generate_content ->
      Backend_gemini.project_history ~tools_present config messages
    | Provider_http_codec.Openai_chat | Provider_http_codec.Glm_chat ->
      Backend_openai_serialize.project_history ~tools_present config messages
  in
  Result.map
    (fun (projection : _ Reasoning_history_projection.projection) -> projection.messages)
    projected
;;

(* [None] is a codec without prefix-bound reasoning, not a successful proof
   for a binding codec. Use source occurrence coordinates, never digest lookup. *)
let retained_prefix_reasoning_indices ~(config : Provider_config.t) ~tools messages =
  match Provider_http_codec.of_config config with
  | Provider_http_codec.Anthropic_messages ->
    Backend_anthropic.retained_prefix_reasoning_indices ~config ~tools messages
  | Provider_http_codec.Ollama_chat | Provider_http_codec.Openai_responses
  | Provider_http_codec.Gemini_generate_content | Provider_http_codec.Openai_chat
  | Provider_http_codec.Glm_chat -> Ok None
;;

let generation_before_send attempt =
  Option.map (fun attempt () ->
    Generation_dispatch.claim attempt |> Result.map_error (function
      | Generation_dispatch.At_capacity ->
        Http_error.ProviderFailure
          { kind = Http_error.Capacity_exhausted
              { scope = Http_error.Failure_scope_account; retry_after = None; model = None }
          ; message = "Shared provider account is at capacity" }
      | Denied reason -> Http_error.AcceptRejected { reason }
      | Unavailable message ->
        Http_error.ProviderFailure
          { kind = Http_error.Unknown_provider_failure { reason = None }; message })) attempt
;;

type serialized_http_request =
  { http_codec : Provider_http_codec.t
  ; body : string
  ; body_sha256 : Agent_core_sha256.t
  ; output_token_receipt : Types.output_token_receipt
  ; message_rows : Request_wire_observer.message_layout option
  }

(* The digest is taken here, once, from the bytes the record keeps. Every
   later fact about this body reads the field. *)
let seal_serialized ~http_codec ~body ~output_token_receipt ~message_rows =
  { http_codec
  ; body
  ; body_sha256 = Agent_core_sha256.digest_string body
  ; output_token_receipt
  ; message_rows
  }
;;

let serialize_http_request_parts
      ~stream
      ~anthropic_serialization_policy
      ~(config : Provider_config.t)
      ~messages
      ~tools
  =
  let http_codec = Provider_http_codec.of_config config in
  let request_result =
    try
      match http_codec with
      | Provider_http_codec.Anthropic_messages ->
        (match
           match anthropic_serialization_policy with
           | Frozen_anthropic_thinking_control anthropic_thinking_control ->
             Backend_anthropic.build_request_artifact_with_thinking_control
               ~anthropic_thinking_control
               ~stream
               ~config
               ~messages
               ~tools
               ()
           | Resolve_nonexact_anthropic_thinking_control ->
             Backend_anthropic.build_request_artifact ~stream ~config ~messages ~tools ()
         with
         | Ok artifact ->
           Ok (Backend_anthropic.request_json artifact,
               Backend_anthropic.request_output_token_receipt artifact,
               Option.map (fun rows -> Request_wire_observer.Grouped rows)
                 (Backend_anthropic.request_message_rows artifact))
         | Error rejection ->
           Error
             (Http_error.AcceptRejected
                { reason =
                    Backend_anthropic.required_output_token_error_message config rejection
                }))
      | Provider_http_codec.Ollama_chat ->
        (match Backend_ollama.build_request_artifact_result ~stream ~config ~messages ~tools () with
         | Ok artifact ->
           Ok (Backend_ollama.request_json artifact,
               Backend_ollama.request_output_token_receipt artifact, None)
         | Error reason -> Error (Http_error.AcceptRejected { reason }))
      | Provider_http_codec.Openai_responses ->
        let artifact = Backend_openai_responses.build_request_artifact
            ~stream ~config ~messages ~tools () in
        Ok (Backend_openai_responses.request_json artifact,
            Backend_openai_responses.request_output_token_receipt artifact, None)
      | Provider_http_codec.Openai_chat ->
        let artifact = Backend_openai.build_request_artifact
            ~stream ~config ~messages ~tools () in
        Ok (Backend_openai.request_json artifact,
            Backend_openai.request_output_token_receipt artifact,
            Option.map (fun rows -> Request_wire_observer.Chat rows)
              (Backend_openai.request_message_rows artifact))
      | Provider_http_codec.Gemini_generate_content ->
        (match Backend_gemini.build_request_artifact_result ~stream ~config ~messages ~tools () with
         | Ok artifact ->
           Ok (Backend_gemini.request_json artifact,
               Backend_gemini.request_output_token_receipt artifact, None)
         | Error reason -> Error (Http_error.AcceptRejected { reason }))
      | Provider_http_codec.Glm_chat ->
        let artifact = Backend_glm.build_request_artifact
            ~stream ~config ~messages ~tools () in
        Ok (Backend_glm.request_json artifact,
            Backend_glm.request_output_token_receipt artifact,
            Option.map (fun rows -> Request_wire_observer.Chat rows)
              (Backend_glm.request_message_rows artifact))
    with
    | Invalid_argument reason -> Error (Http_error.AcceptRejected { reason })
  in
  Result.map (fun (json, output_token_receipt, message_rows) ->
    http_codec, json, output_token_receipt, message_rows) request_result
;;

let serialize_http_request_body_with_thinking_control
      ~anthropic_thinking_control
      ~config
      ~messages
      ~tools
  =
  serialize_http_request_parts
    ~stream:false
    ~anthropic_serialization_policy:
      (Frozen_anthropic_thinking_control anthropic_thinking_control)
    ~config
    ~messages
    ~tools
  |> Result.map (fun (_http_codec, json, _output_token_receipt, _message_rows) ->
    Compact_json.to_string json)
;;

let serialize_http_request_body ~(config : Provider_config.t) ~messages ~tools =
  serialize_http_request_parts
    ~stream:false
    ~anthropic_serialization_policy:Resolve_nonexact_anthropic_thinking_control
    ~config
    ~messages
    ~tools
  |> Result.map (fun (_http_codec, json, _output_token_receipt, _message_rows) ->
    Compact_json.to_string json)
;;

let serialize_gemini_cached_http_request
      ~stream
      ~cached_content
      ~(config : Provider_config.t)
      ~messages
      ~tools
  =
  match
    Backend_gemini.build_request_artifact_result
      ~stream
      ~cached_content
      ~config
      ~messages
      ~tools
      ()
  with
  | Ok artifact ->
    Ok
      (seal_serialized
         ~http_codec:(Provider_http_codec.of_config config)
         ~body:(Backend_gemini.request_payload artifact)
         ~message_rows:None
         ~output_token_receipt:(Backend_gemini.request_output_token_receipt artifact))
  | Error reason -> Error (Http_error.AcceptRejected { reason })
;;

(* The one place a request tree becomes the bytes the transport sends.
   Streaming fields join the tree before its single encoding, so no codec
   encodes the whole request only to parse and encode it again (#55637).
   Gemini streams through its URL and Responses through the builder's own
   [stream] member, so their trees go out as built. *)
let encode_final_body ~stream ~http_codec json =
  let with_stream_fields fields =
    Http_request_stream.encode ~fields json
    |> Result.map_error (fun reason -> Http_error.AcceptRejected { reason })
  in
  match stream, http_codec with
  | false, ( Provider_http_codec.Anthropic_messages | Ollama_chat | Openai_responses
           | Openai_chat | Gemini_generate_content | Glm_chat )
  | true, (Provider_http_codec.Gemini_generate_content | Openai_responses) ->
    Ok (Compact_json.to_string json)
  | true, (Provider_http_codec.Anthropic_messages | Ollama_chat) ->
    with_stream_fields Http_request_stream.Stream_only
  | true, (Provider_http_codec.Openai_chat | Glm_chat) ->
    (* OpenAI-compatible streaming returns token usage only when the request
       also sets stream_options.include_usage. Anthropic and Ollama carry usage
       natively, so they keep stream:true only. *)
    with_stream_fields Http_request_stream.Stream_with_usage
;;

(* Serialize the exact body shape used by the built-in HTTP transport. The
   body is the provider's to accept or refuse; nothing here measures it
   against a limit of its own. *)
let serialize_http_request
      ~stream
      ~(config : Provider_config.t)
      ~messages
      ~tools
  =
  Result.bind
    (serialize_http_request_parts
       ~stream
       ~anthropic_serialization_policy:Resolve_nonexact_anthropic_thinking_control
       ~config
       ~messages
       ~tools)
    (fun (http_codec, json, output_token_receipt, message_rows) ->
       encode_final_body ~stream ~http_codec json
       |> Result.map (fun body ->
         seal_serialized ~http_codec ~body ~output_token_receipt ~message_rows))
;;

let serialization_observation
      ~capture_id
      ~(config : Provider_config.t)
      ~stream
      (serialized : serialized_http_request)
  =
  { Request_wire_observer.phase = Pre_dispatch_serialization
  ; capture_id
  ; provider = Provider_config.string_of_provider_kind config.kind
  ; model = config.model_id
  ; http_codec = Provider_http_codec.fingerprint_tag serialized.http_codec
  ; stream
  ; body_bytes = String.length serialized.body
  ; body_sha256 = Agent_core_sha256.to_hex serialized.body_sha256
  ; message_rows = serialized.message_rows
  }
;;

let with_request_metadata ~body run =
  Http_request_observer.with_request_metadata ~body ~metadata:(fun () ->
    let open Http_request_observer in
    let unavailable = {tool_inventory=Tools_unavailable;components=Components_unavailable} in
    match Json_util.from_string_bounded body with
    | Ok (`Assoc fields as json) ->
      let tool_inventory = match List.filter_map (fun (name,value) ->
        if String.equal name "tools" then Some value else None) fields with
       | [] -> No_tools_member
       | [`List entries as tools] ->
         let json = Yojson.Safe.to_string tools in
         Tools_member {wire_entries=List.length entries;json_bytes=String.length json;
           json_sha256=Agent_core_sha256.hex json}
       | [_] | _ :: _ :: _ -> Tools_unavailable in
      let components =
        if not (String.equal (Yojson.Safe.to_string json) body) then Components_unavailable
        else
          let members = List.map (fun (name,value) ->
            let json = Yojson.Safe.to_string value in
            { name;
              wire_bytes=String.length (Yojson.Safe.to_string (`Assoc [name,value])) - 2;
              value_json_bytes=String.length json;
              value_json_sha256=Agent_core_sha256.hex json }) fields in
          let framing_bytes = match members with [] -> 2 | _ :: _ -> List.length members + 1 in
          Json_object_members {members;framing_bytes} in
      {tool_inventory;components}
    | Ok (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _)
    | Error _ -> unavailable) run
;;

let observe_pre_dispatch_serialization ?request_wire_observer ~messages observation =
  match request_wire_observer with
  | None -> ()
  | Some try_observe ->
    let result = Request_wire_observer.observe_input ~messages try_observe observation in
    (match result with
     | Ok () -> ()
     | Error failure ->
       (* Request observation is diagnostic. A full caller-owned queue or an
          ordinary callback bug cannot reinterpret a request that passed typed
          provider admission as a provider failure. *)
       Diag.warn
         "request_wire_observer"
         "pre-dispatch serialization observation was not accepted: %s"
         (Request_wire_observer.show_failure failure))
;;

(** Strip query string and userinfo from a URL before logging.  A caller-owned
    [Provider_config.t] may contain an arbitrary endpoint; a misconfigured one like
    [https://user:token@api.example.com/v1?token=abc] must not leak the
    secret to stderr. *)
let sanitize_url_for_log = Api_common.sanitize_url_for_log

let http_error_diagnostic_body
      ~provider_name
      ~(config : Provider_config.t)
      ~url
      ~code
      ~(body : string)
  =
  let trimmed = String.trim body in
  if trimmed <> ""
  then Secret_redactor.redact_string body
  else
    Printf.sprintf
      "empty HTTP %d response from provider=%s model=%s base_url=%s request_path=%s \
       url=%s"
      code
      provider_name
      config.model_id
      (sanitize_url_for_log config.base_url)
      (sanitize_url_for_log config.request_path)
      (sanitize_url_for_log url)
;;

let structured_provider_refusal (refusal : Http_error.http_error) =
  match refusal with
  | Http_error.HttpError { code; body = Http_error.Received body; retry_after_header } ->
    (match Retry.classify_structured_refusal ~retry_after_header ~status:code ~body with
     | Some (Retry.Structured_context_overflow { message; limit }) ->
       Http_error.ProviderFailure
         { kind = Http_error.Context_overflow { limit }; message }
     | Some (Retry.Structured_account_quota { message; retry_after })
       when code <> 402 ->
       (* Preserve HTTP 402 on the HttpError status path so [PaymentRequired]
          retains its Payment_refused distinction; promote structured 400/403/429
          account-quota envelopes (e.g. OpenCode Go GoUsageLimitError, OpenAI
          insufficient_quota) to typed Hard_quota carrying retry_after. *)
       Http_error.ProviderFailure
         { kind = Http_error.Hard_quota { retry_after }; message }
     | Some (Retry.Structured_account_quota _) | None -> refusal)
  | Http_error.HttpError
      { body = Http_error.Received_not_json _ | Http_error.Not_received_in_window; _ }
  | Http_error.NetworkError _ | Http_error.Connect_failed _
  | Http_error.TimeoutError _
  | Http_error.AcceptRejected _
  | Http_error.ProviderTerminal _
  | Http_error.ProviderFailure _ -> refusal
;;

let provider_refusal ~(http_codec : Provider_http_codec.t) (refusal : Http_error.http_error) =
  match http_codec with
  | Provider_http_codec.Glm_chat ->
    (match refusal with
     | Http_error.HttpError { body = Http_error.Received body; retry_after_header; code = _ }
       ->
       let envelope =
         (* [Yojson.Safe.Util] raises on a body whose [error] is not an object
            (a bare string, a number); such a body names no code. *)
         try Backend_glm.check_glm_error body with
         | Yojson.Safe.Util.Type_error _ -> None
       in
       (* The wait the refusal stated travels with the promoted failure, as
          [Retry.classify_error] carries it on the status path. *)
       let retry_after = Retry.resolve_retry_after ~body ~header:retry_after_header in
       (match Option.bind envelope (Backend_glm.provider_failure_of_glm_error ~retry_after) with
        | Some failure -> failure
        | None -> structured_provider_refusal refusal)
     (* Only a body that arrived and was kept carries the envelope's code; a
        refusal whose body was not JSON, or whose body the caller's window
        cut, has none to read and keeps the class the status alone supports. *)
     | Http_error.HttpError
         { body = Http_error.Received_not_json _ | Http_error.Not_received_in_window; _ }
     | Http_error.NetworkError _ | Http_error.Connect_failed _
     | Http_error.TimeoutError _
     | Http_error.AcceptRejected _
     | Http_error.ProviderTerminal _
     | Http_error.ProviderFailure _ -> refusal)
  | Provider_http_codec.Anthropic_messages
  | Provider_http_codec.Openai_chat
  | Provider_http_codec.Openai_responses
  | Provider_http_codec.Ollama_chat
  | Provider_http_codec.Gemini_generate_content -> structured_provider_refusal refusal
;;

let header_name_eq left right =
  String.equal (String.lowercase_ascii left) (String.lowercase_ascii right)
;;

let merge_trace_context_headers headers trace_context =
  match trace_context with
  | [] -> headers
  | _ :: _ ->
    let is_trace_header name =
      List.exists (fun (trace_name, _) -> header_name_eq name trace_name) trace_context
    in
    List.filter (fun (name, _) -> not (is_trace_header name)) headers @ trace_context
;;

let config_with_trace_context config trace_context =
  match trace_context with
  | [] -> config
  | _ :: _ ->
    { config with
      Provider_config.headers =
        merge_trace_context_headers config.Provider_config.headers trace_context
    }
;;
