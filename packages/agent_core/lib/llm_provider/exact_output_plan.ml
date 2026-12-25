module Sha256 = Agent_core_sha256

open Result.Syntax

type fingerprint = Fingerprint of string

type output_admission_error =
  | Explicit_capability_snapshot_required
  | Unsupported_output_contract of
      { provider_kind : Provider_config.provider_kind
      ; model_id : string
      ; response_format : Types.response_format
      }
  | Unsupported_exact_cross_feature
  | Global_admission_not_allowed
  | Invalid_connect_timeout of float
  | Invalid_body_timeout of float
  | Missing_deadline of { provider_id : string option }
      (** No body timeout is declared. The body timeout is the only budget
          that bounds the whole request; the connect timeout ends when the
          response headers arrive. Without it a provider that sends headers
          and then stalls the body hangs the request for the life of the
          connection -- measured at 13.3h on an exact-output lane (#36979).
          A connect timeout alone does not satisfy this rule. [provider_id]
          is the config's own, carried so the refusal can name the provider
          whose declaration is missing; [None] when the config names none. *)
  | Caller_supplied_header_not_allowed of string
  | Unsupported_image_input
  | Unsupported_document_input
  | Unsupported_audio_input
  | Unsupported_system_prompt
  | Provider_request_rejected of Http_error.http_error
  | Request_serialization_rejected of Http_error.http_error

type json_validation_provenance =
  | Json_syntax_validated
  | Provider_schema_requested_client_validation_required

type normalized_output =
  { value : Yojson.Safe.t
  ; validation : json_validation_provenance
  }

type incomplete_stop =
  | End_turn
  | Tool_use
  | Stop_sequence
  | Refusal
  | Content_filter
  | Repetition_truncation
  | Pause_turn
  | Compaction
  | Unmatched_tool_calls
  | Unknown_stop of string

type window_output =
  | No_output
  | Partial_output

let stop_reason_of_incomplete_stop : incomplete_stop -> Types.stop_reason = function
  | End_turn -> Types.EndTurn
  | Tool_use -> Types.StopToolUse
  | Stop_sequence -> Types.StopSequence
  | Refusal -> Types.Refusal
  | Content_filter -> Types.ContentFilter
  | Repetition_truncation -> Types.RepetitionTruncation
  | Pause_turn -> Types.PauseTurn
  | Compaction -> Types.Compaction
  | Unmatched_tool_calls -> Types.UnmatchedToolCalls
  | Unknown_stop token -> Types.Unknown token
;;

type output_normalization_error =
  | Output_limit_stopped
  | Window_stopped of window_output
  | Incomplete_structured_response of incomplete_stop
  | Missing_structured_text
  | Ambiguous_structured_text of int
  | Unexpected_structured_content
  | Invalid_json of string

type frozen_wire_request =
  { generation_authority : Generation_dispatch.authority option
  ; response_codec : Provider_http_codec.t
  ; provider_kind : Provider_config.provider_kind
  ; url : string
  ; headers : (string * string) list
  ; body : string
  ; body_sha256 : string
  ; connect_timeout_s : float option
  ; body_timeout_s : float option
  }

type binding_observation =
  { provider_id : string option
  ; model_id : string
  ; provider_kind : Provider_config.provider_kind
  ; endpoint : string
  }

type t =
  { response_format : Types.response_format
  ; wire : frozen_wire_request
  ; dispatch_request : Http_client.validated_sync_request
  ; fingerprint : fingerprint
  ; binding : binding_observation
  }

type preflight =
  { prepared : Prepared_completion_request.t
  ; exact_completion_artifact : Exact_output_count_tokens.exact_completion_artifact option
  ; config : Provider_config.t
  ; capabilities : Capabilities.capabilities
  ; response_format : Types.response_format
  ; wire : frozen_wire_request
  ; dispatch_request : Http_client.validated_sync_request
  }

type admission_basis =
  | Measured_context_fit of Prepared_completion_request.context_fit
  | Token_measurement_not_required

type finalization_error =
  | Token_measurement_required of Serving_constraint.t
  | Measured_request_mismatch

let sha256 value = Sha256.(to_hex (digest_string value))

let canonical_response_format = function
  | Types.JsonSchema (Types.Raw_schema schema) ->
    Types.JsonSchema (Types.Raw_schema (Yojson.Safe.sort schema))
  | Types.JsonSchema (Types.Named_schema named) ->
    Types.JsonSchema (Types.Named_schema { named with schema = Yojson.Safe.sort named.schema })
  | (Types.Off | Types.JsonMode) as response_format -> response_format
;;

let contract_is_supported
      (config : Provider_config.t)
      (capabilities : Capabilities.capabilities)
  =
  match config.response_format with
  | Types.Off -> true
  | Types.JsonMode ->
    capabilities.supports_response_format_json
    && Provider_http_codec.supports_json_mode (Provider_http_codec.of_config config)
  | Types.JsonSchema _ -> capabilities.supports_structured_output
;;

let validate_timeout ~invalid = function
  | None -> Ok ()
  | Some seconds when Float.is_finite seconds && seconds > 0.0 -> Ok ()
  | Some seconds -> Error (invalid seconds)
;;

(* Each [validate_timeout] accepts [None] on its own; this rule decides which
   absence is refused. The connect deadline ends when the response headers
   arrive, so a connect-only wire still reads the body with no deadline. The
   body deadline is a total request ceiling, so it is the one budget every
   exact wire must carry. *)
let require_body_deadline ~body_timeout_s : (unit, [ `Missing_deadline ]) result =
  match body_timeout_s with
  | Some (_ : float) -> Ok ()
  | None -> Error `Missing_deadline
;;

let content_uses_exact_cross_feature = function
  | Types.ToolUse _
  | Types.ToolReference _
  | Types.ToolResult _
  | Types.Thinking _
  | Types.ReasoningDetails _
  | Types.RedactedThinking _ -> true
  | Types.Text _ | Types.Image _ | Types.Document _ | Types.Audio _ -> false
;;

let contains_reserved_response_phase_metadata metadata =
  List.exists
    (fun (key, _) ->
       String.equal key Backend_openai_responses.response_phase_metadata_key)
    metadata
;;

let uses_anthropic_schema_prefill (config : Provider_config.t) messages =
  match config.kind, config.response_format, List.rev messages with
  | ( Provider_config.Anthropic
    , Types.JsonSchema _
    , ({ role = Types.Assistant; _ } : Types.message) :: _ ) -> true
  | ( Provider_config.Anthropic
    , Types.JsonSchema _
    , ([] | ({ role = Types.System | Types.User | Types.Tool; _ } : Types.message) :: _) )
    -> false
  | Provider_config.Anthropic, (Types.Off | Types.JsonMode), _
  | ( ( Provider_config.Kimi
      | Provider_config.OpenAI_compat
      | Provider_config.Ollama
      | Provider_config.Gemini
      | Provider_config.Glm )
    , _
    , _ ) -> false
;;

let request_uses_exact_cross_feature (request : Llm_transport.completion_request) =
  let config = request.config in
  (* A binding's explicit effort is a validated request control, like
     [enable_thinking]; it does not add tools or reasoning history. *)
  request.tools <> []
  || config.tool_stream
  || config.disable_parallel_tool_use
  || (match config.tool_choice with
      | None | Some Types.None_ -> false
      | Some (Types.Auto) | Some (Types.Any) | Some (Types.Tool _) -> true)
  || Option.is_some config.preserve_thinking
  || uses_anthropic_schema_prefill config request.messages
  || List.exists
       (fun (message : Types.message) ->
          message.role = Types.Tool
          || contains_reserved_response_phase_metadata message.metadata
          || List.exists content_uses_exact_cross_feature message.content)
       request.messages
;;

let is_wire_default_header (name, value) =
  String.lowercase_ascii (String.trim name) = "content-type"
  && String.lowercase_ascii (String.trim value) = "application/json"
;;

let caller_supplied_header_name headers =
  (* The default header list [Provider_config.make] injects when the caller
     passes no ~headers is configuration, not caller supply: it is the wire-owned
     application/json pair (matched case-insensitively) and carries no caller
     identity. Treating it as caller-supplied rejects every exact preflight,
     including the credential-freeze preflight #35091 added.
     We filter out wire-default headers so that any genuinely caller-supplied
     header (including custom Content-Type values or extra headers alongside
     defaults) is accurately identified and blamed regardless of list order. *)
  match List.find_opt (fun h -> not (is_wire_default_header h)) headers with
  | None -> None
  | Some (name, _) -> Some name
;;

let rec content_capability_rejection capabilities = function
  | [] -> None
  | Types.Image _ :: _ when not capabilities.Capabilities.supports_image_input ->
    Some Unsupported_image_input
  | Types.Document _ :: _ when not capabilities.Capabilities.supports_document_input ->
    Some Unsupported_document_input
  | Types.Audio _ :: _ ->
    (* No provider-neutral audio representability contract is frozen into an
       exact plan yet. Generic audio capability alone is insufficient. *)
    Some Unsupported_audio_input
  | Types.ToolResult { content_blocks = Some blocks; _ } :: rest ->
    (match content_capability_rejection capabilities blocks with
     | Some _ as rejection -> rejection
     | None -> content_capability_rejection capabilities rest)
  | ( Types.Text _
    | Types.Thinking _
    | Types.ReasoningDetails _
    | Types.RedactedThinking _
    | Types.ToolUse _
    | Types.ToolReference _
    | Types.ToolResult _
    | Types.Image _
    | Types.Document _ )
    :: rest -> content_capability_rejection capabilities rest
;;

let request_capability_rejection
      (config : Provider_config.t)
      (capabilities : Capabilities.capabilities)
      messages
  =
  let has_system_prompt =
    match config.system_prompt with
    | Some value -> not (Api_common.string_is_blank value)
    | None -> false
  in
  if
    (not capabilities.supports_system_prompt)
    && (has_system_prompt
        || List.exists
             (fun (message : Types.message) -> message.role = Types.System)
             messages)
  then Some Unsupported_system_prompt
  else
    List.find_map
      (fun (message : Types.message) ->
         content_capability_rejection capabilities message.content)
      messages
;;

let add_part buffer value =
  Buffer.add_string buffer (string_of_int (String.length value));
  Buffer.add_char buffer ':';
  Buffer.add_string buffer value
;;

let option_float = function
  | None -> "none"
  | Some value -> Printf.sprintf "some:%.17g" value
;;

let plan_fingerprint
      ~(config : Provider_config.t)
      ~(capabilities : Capabilities.capabilities)
      ~(wire : frozen_wire_request)
      ~admission_basis
  =
  let material = Buffer.create 512 in
  let version, admission_material =
    match admission_basis with
    | Measured_context_fit fit ->
      ( "agent_core-exact-output-plan-v2"
      , [ string_of_int fit.input_tokens
        ; string_of_int fit.reserved_output_tokens
        ; string_of_int fit.max_context_tokens
        ] )
    | Token_measurement_not_required -> "agent_core-exact-output-plan-unmeasured-v1", []
  in
  List.iter
    (add_part material)
    ([ version
     ; Provider_http_codec.fingerprint_tag wire.response_codec
     ; Provider_config.string_of_provider_kind wire.provider_kind
     ; Option.value config.provider_id ~default:""
     ; config.model_id
     ; wire.url
     ; wire.body_sha256
     ; Yojson.Safe.to_string (Types.response_format_to_json config.response_format)
     ; (if capabilities.supports_response_format_json then "1" else "0")
     ; (if capabilities.supports_structured_output then "1" else "0")
     ; Capability_vocab.json_schema_dialect_to_string capabilities.json_schema_dialect
     ]
     @ admission_material
     @ [ option_float wire.connect_timeout_s
       ; option_float wire.body_timeout_s
       ; string_of_int (List.length wire.headers)
       ]);
  List.iter
    (fun (name, value) ->
       add_part material name;
       add_part material (if Secret_patterns.is_sensitive_header_name name then "<redacted>" else value))
    wire.headers;
  Fingerprint (sha256 (Buffer.contents material))
;;

let freeze_config_response_format (config : Provider_config.t) response_format =
  { config with response_format }
;;

let binding_for_url (config : Provider_config.t) url =
  { provider_id = config.provider_id
  ; model_id = config.model_id
  ; provider_kind = config.kind
  ; endpoint =
      Uri.of_string url
      |> Uri.with_uri ~userinfo:None ~query:None ~fragment:None
      |> Uri.to_string
  }
;;

let binding_of_config config =
  binding_for_url config (Complete_sampling.request_url ~config ~stream:false)
let binding_observation (plan : t) = plan.binding

type frozen_serialization =
  { response_codec : Provider_http_codec.t
  ; body : string
  ; exact_completion_artifact : Exact_output_count_tokens.exact_completion_artifact option
  }

let exact_artifact_error (config : Provider_config.t) = function
  | Exact_output_count_tokens.Output_token_resolution_failed error ->
    Provider_request_rejected
      (Http_error.AcceptRejected
         { reason = Backend_anthropic.required_output_token_error_message config error })
  | Exact_output_count_tokens.Invalid_completion_request reason ->
    Request_serialization_rejected (Http_error.AcceptRejected { reason })
  | Exact_output_count_tokens.Input_count_failed _ ->
    Request_serialization_rejected
      (Http_error.AcceptRejected
         { reason = "exact completion artifact rejected a supported measurement wire" })
;;

let freeze_serialization
      ~anthropic_thinking_control
      ~auth_headers
      ~declared_headers
      ~(config : Provider_config.t)
      (request : Llm_transport.completion_request)
  =
  if Exact_output_count_tokens.supports_completion_request_measurement config
  then (
    match
      Exact_output_count_tokens.freeze_exact_completion_artifact
        ~anthropic_thinking_control
        ~auth_headers
        ~declared_headers
        request
    with
    | Error error -> Error (exact_artifact_error config error)
    | Ok exact_completion_artifact ->
      let body =
        Exact_output_count_tokens.exact_completion_generation_body
          exact_completion_artifact
      in
      Ok
        { response_codec = Provider_http_codec.of_config config
        ; body
        ; exact_completion_artifact = Some exact_completion_artifact
        })
  else (
    match
      Complete_common.serialize_http_request_body_with_thinking_control
        ~stream:false
        ~anthropic_thinking_control
        ~config
        ~messages:request.messages
        ~tools:request.tools
    with
    | Error error -> Error (Request_serialization_rejected error)
    | Ok body ->
      Ok { response_codec = Provider_http_codec.of_config config
         ; body; exact_completion_artifact = None })
;;

let preflight
      ~config:(original_config : Provider_config.t)
      ~declared_headers
      ~messages
      ~body_timeout_s
      ~anthropic_thinking_control
  =
  match original_config.model_capabilities_override with
  | None -> Error Explicit_capability_snapshot_required
  | Some capabilities ->
    let response_format = canonical_response_format original_config.response_format in
    let config = freeze_config_response_format original_config response_format in
    let prepared =
      Prepared_completion_request.prepare ~config ~messages ?body_timeout_s ()
    in
    let request = Prepared_completion_request.request prepared in
    let* auth_headers = Provider_config.resolve_auth_headers config
      |> Result.map_error (fun reason -> Provider_request_rejected (Http_error.AcceptRejected { reason })) in
    if request_uses_exact_cross_feature request
    then Error Unsupported_exact_cross_feature
    else if Option.is_some config.max_concurrent_requests
    then Error Global_admission_not_allowed
    else
      let* () =
        validate_timeout
          ~invalid:(fun seconds -> Invalid_connect_timeout seconds)
          config.connect_timeout_s
      in
      let* () =
        validate_timeout
          ~invalid:(fun seconds -> Invalid_body_timeout seconds)
          request.body_timeout_s
      in
      let* () =
        require_body_deadline ~body_timeout_s:request.body_timeout_s
        |> Result.map_error (fun `Missing_deadline ->
          Missing_deadline { provider_id = config.provider_id })
      in
      if not (contract_is_supported config capabilities)
    then
      Error
        (Unsupported_output_contract
           { provider_kind = config.kind; model_id = config.model_id; response_format })
    else (
      match request_capability_rejection config capabilities request.messages with
      | Some rejection -> Error rejection
      | None ->
        (match caller_supplied_header_name config.headers with
         | Some name -> Error (Caller_supplied_header_not_allowed name)
         | None ->
           (match
              Complete_common.validate_all_with_thinking_control
                ~anthropic_thinking_control
                config
            with
            | Error error -> Error (Provider_request_rejected error)
            | Ok () ->
              (match
                 freeze_serialization
                   ~anthropic_thinking_control
                   ~auth_headers
                   ~declared_headers
                   ~config
                   request
               with
               | Error error -> Error error
               | Ok { response_codec; body; exact_completion_artifact } ->
                 let body_sha256 = sha256 body in
                 let headers =
                   Exact_output_declared_headers.request_headers
                     ~kind:config.kind
                     ~auth_headers
                     ~body
                     declared_headers
                 in
                 let url = Complete_sampling.request_url ~config ~stream:false in
                 (* The URL and headers are parsed here, once, so a binding
                    whose endpoint or header cannot be sent is refused before
                    it is admitted rather than when its turn to dispatch
                    comes. *)
                 (match Http_client.prepare_sync_request ~url ~headers ~body with
                  | Error error -> Error (Provider_request_rejected error)
                  | Ok dispatch_request ->
                    let wire =
                      { response_codec
                      ; generation_authority = config.generation_authority
                      ; provider_kind = config.kind
                      ; url
                      ; headers
                      ; body
                      ; body_sha256
                      ; connect_timeout_s = config.connect_timeout_s
                      ; body_timeout_s = request.body_timeout_s
                      }
                    in
                    Ok
                      { prepared
                      ; exact_completion_artifact
                      ; config
                      ; capabilities
                      ; response_format
                      ; wire
                      ; dispatch_request
                      })))))
;;

let prepared_request (preflight : preflight) = preflight.prepared

let measurement_request (preflight : preflight) =
  match preflight.exact_completion_artifact with
  | Some artifact ->
    Ok (Exact_output_count_tokens.exact_completion_measurement_request artifact)
  | None ->
    Error
      (Exact_output_count_tokens.Input_count_failed
         (Input_token_count.Unsupported
            { protocol = Input_token_count.Anthropic_messages_count_tokens
            ; model_id = preflight.config.model_id
            }))
;;

let serving_constraint (preflight : preflight) =
  Prepared_completion_request.serving_constraint preflight.prepared
;;

let preflight_connect_timeout_s (preflight : preflight) = preflight.wire.connect_timeout_s
let preflight_body_timeout_s (preflight : preflight) = preflight.wire.body_timeout_s
let preflight_request_body_sha256 (preflight : preflight) = preflight.wire.body_sha256

let preflight_request_body_bytes (preflight : preflight) =
  String.length preflight.wire.body
;;

let resolve_context_limit (preflight : preflight) =
  Prepared_completion_request.resolve_context_limit preflight.prepared
;;

let finalize preflight admission_basis =
  let fingerprint =
    plan_fingerprint
      ~config:preflight.config
      ~capabilities:preflight.capabilities
      ~wire:preflight.wire
      ~admission_basis
  in
  { response_format = preflight.response_format
  ; wire = preflight.wire
  ; dispatch_request = preflight.dispatch_request
  ; fingerprint
  ; binding = binding_for_url preflight.config preflight.wire.url
  }
;;

let finalize_unmeasured preflight =
  match serving_constraint preflight with
  | Some constraint_ -> Error (Token_measurement_required constraint_)
  | None -> Ok (finalize preflight Token_measurement_not_required)
;;

let finalize_measured preflight admitted =
  let admitted_request = Prepared_completion_request.admitted_request admitted in
  if admitted_request != preflight.prepared
  then Error Measured_request_mismatch
  else
    Ok
      (finalize
         preflight
         (Measured_context_fit (Prepared_completion_request.admitted_fit admitted)))
;;

let fingerprint (plan : t) = plan.fingerprint
let response_format (plan : t) = plan.response_format
let request_body_sha256 (plan : t) = plan.wire.body_sha256
let generation_dispatch (plan : t) =
  Generation_dispatch.prepare plan.wire.generation_authority ~url:plan.wire.url
    ~headers:plan.wire.headers ~body_sha256:plan.wire.body_sha256
;;
let dispatch_request (plan : t) = plan.dispatch_request
let request_body (plan : t) = plan.wire.body
let response_codec (plan : t) = plan.wire.response_codec
let provider_kind (plan : t) = plan.wire.provider_kind
let connect_timeout_s (plan : t) = plan.wire.connect_timeout_s
let body_timeout_s (plan : t) = plan.wire.body_timeout_s

let structured_text content =
  let rec loop texts = function
    | [] ->
      (match List.rev texts with
       | [] -> Error Missing_structured_text
       | [ text ] -> Ok text
       | values -> Error (Ambiguous_structured_text (List.length values)))
    | Types.Text text :: rest -> loop (text :: texts) rest
    | (Types.Thinking _ | Types.ReasoningDetails _ | Types.RedactedThinking _) :: rest ->
      loop texts rest
    | ( Types.ToolUse _
      | Types.ToolReference _
      | Types.ToolResult _
      | Types.Image _
      | Types.Document _
      | Types.Audio _ )
      :: _ -> Error Unexpected_structured_content
  in
  loop [] content
;;

let normalize_json validation text =
  try
    let value = Json_util.from_string_bounded_exn text in
    Ok { value; validation }
  with
  | Yojson.Json_error detail -> Error (Invalid_json detail)
;;

(* Every exact plan asks for JSON. Under [Off] the prompt asks for it and the
   answer is read here, the same way [JsonMode] answers are: the provider
   enforced nothing more than the prompt did. *)
let normalize_text response_format text =
  match response_format with
  | Types.Off | Types.JsonMode -> normalize_json Json_syntax_validated text
  | Types.JsonSchema _ ->
    normalize_json Provider_schema_requested_client_validation_required text
;;

let normalize_response response_format (response : Types.api_response) =
  match response.stop_reason with
  | Types.EndTurn | Types.StopSequence ->
    (match structured_text response.content with
     | Error _ as error -> error
     | Ok text -> normalize_text response_format text)
  | Types.StopToolUse ->
    (match structured_text response.content with
     | Error Unexpected_structured_content as error -> error
     | Ok _
     | Error Missing_structured_text
     | Error (Ambiguous_structured_text _)
     | Error (Output_limit_stopped | Window_stopped _ | Incomplete_structured_response _)
     | Error (Invalid_json _) -> Error (Incomplete_structured_response Tool_use))
  | Types.MaxTokens -> Error Output_limit_stopped
  (* The empty answer is the one every completion consumer calls empty
     ([Complete_common.ensure_nonempty_completion]). *)
  | Types.ContextWindowExceeded ->
    Error (Window_stopped (if Complete_common.has_no_output response then No_output else Partial_output))
  | Types.Refusal -> Error (Incomplete_structured_response Refusal)
  | Types.ContentFilter -> Error (Incomplete_structured_response Content_filter)
  | Types.RepetitionTruncation -> Error (Incomplete_structured_response Repetition_truncation)
  | Types.PauseTurn -> Error (Incomplete_structured_response Pause_turn)
  | Types.Compaction -> Error (Incomplete_structured_response Compaction)
  | Types.UnmatchedToolCalls -> Error (Incomplete_structured_response Unmatched_tool_calls)
  | Types.Unknown token -> Error (Incomplete_structured_response (Unknown_stop token))
;;

let normalize (plan : t) response = normalize_response plan.response_format response
