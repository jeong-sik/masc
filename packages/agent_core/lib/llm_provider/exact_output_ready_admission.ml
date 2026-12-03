module Plan = Exact_output_plan
module Flow_admission = Exact_output_flow_admission
module Resolver = Exact_output_resolver
module Gemini_schema = Exact_output_gemini_schema
module Caps = Capabilities
module PC = Provider_config

type schema_fingerprint = Schema_fingerprint of string
type domain_schema = Domain_schema of Yojson.Safe.t

type minimum_guarantee =
  | Json_syntax
  | Provider_schema

type actual_assurance =
  | Json_syntax_only
  | Provider_schema_requested

type output_requirement =
  { schema : domain_schema
  ; source_schema_fingerprint : schema_fingerprint
  ; minimum_guarantee : minimum_guarantee
  }

type plan_provenance =
  { source_schema_fingerprint : schema_fingerprint
  ; effective_schema_fingerprint : schema_fingerprint option
  ; actual_assurance : actual_assurance
  ; catalog_generation : Resolver.catalog_generation
  ; catalog_evidence : Resolver.catalog_evidence
  ; target_identity : Resolver.target_identity
  }

type ready_plan =
  { plan : Plan.t
  ; provenance : plan_provenance
  ; plan_fingerprint : string
  ; request_body_sha256 : string
  ; catalog_generation : Resolver.catalog_generation
  ; catalog_evidence : Resolver.catalog_evidence
  ; target_identity : Resolver.target_identity
  ; measurement : Flow_admission.measurement_evidence
  }

type token_capacity_observation =
  { accepted_through_tokens : int
  ; rejected_from_tokens : int option
  }

type token_capacity_rejection =
  | Capacity_evidence_not_yet_valid of
      { now_unix_s : int
      ; checked_at_unix_s : int
      }
  | Capacity_evidence_expired of
      { now_unix_s : int
      ; expires_at_unix_s : int
      }
  | Capacity_boundary_unknown of
      { input_tokens : int
      ; accepted_through_tokens : int
      ; rejected_from_tokens : int option
      }
  | Capacity_input_rejected of
      { input_tokens : int
      ; accepted_through_tokens : int
      ; rejected_from_tokens : int
      }

type context_fit = Prepared_completion_request.context_fit

type wire_admission_error =
  | Capability_snapshot_missing
  | Output_contract_unavailable
  | Cross_feature_not_allowed
  | Global_admission_not_allowed
  | Invalid_connect_timeout
  | Invalid_body_timeout
  | Missing_deadline of { provider_id : string option }
      (** The plan's refusal, with the provider it names. The bare kind
          told an operator neither which provider lacked the declaration nor
          that a connect deadline does not stand in for it (#38779). *)
  | Caller_supplied_header_not_allowed
  | Unsupported_image_input
  | Unsupported_document_input
  | Unsupported_audio_input
  | Unsupported_system_prompt
  | Token_measurement_required of token_capacity_observation
  | Context_limit_unavailable
  | Invalid_context_limit
  | Output_reservation_unavailable
  | Measured_context_window_exceeded of context_fit
  | Measured_serving_constraint_rejected of token_capacity_rejection
  | Token_measurement_failed
  | Unsupported_target_model of { model_id : string }
  | Target_request_rejected of Http_client.http_error
      (** What the provider config or its credentials refused, kept as the
          transport said it. Dropping it left the operator with the bare kind
          name for a refusal whose cause is the only actionable part: the
          Librarian's ollama_cloud slot read
          "wire_admission_rejected:target_request_rejected" on every run for
          three days while the refusal itself named the model and the control
          it could not send (#37674). *)
  | Request_serialization_rejected of Http_client.http_error
      (** What the serializer refused, kept as it said it. *)
  | Measured_request_mismatch
      (** The measured request is not the one the plan froze. No transport
          refused anything here, so there is no refusal to carry. *)

type admission_error =
  | Provider_schema_unavailable
  | Unsupported_schema_keyword of string
  | Unsupported_schema_type of string
  | Invalid_schema
  | Wire_admission_rejected of wire_admission_error

type request_body_projection = { actual_bytes : int }

type request_target =
  { config : PC.t
  ; capabilities : Caps.capabilities
  ; anthropic_thinking_control : Caps.anthropic_thinking_control option
  ; body_timeout_s : float option
  ; declared_headers : Exact_output_declared_headers.t
  ; model_admitted : bool
  }

type 'callback_error flow_request_error =
  | Flow_request_admission_failed of admission_error * Flow_admission.measurement_evidence
  | Flow_request_measurement_start_failed of string
  | Flow_request_before_measurement_dispatch_failed of
      Flow_admission.measurement_receipt * 'callback_error
  | Flow_request_measurement_terminal_callback_failed of
      Flow_admission.measurement_receipt * 'callback_error

open Result.Syntax

let fingerprint_schema schema =
  Yojson.Safe.sort schema
  |> Yojson.Safe.to_string
  |> Agent_core_sha256.digest_string
  |> Agent_core_sha256.to_hex
  |> fun value -> Schema_fingerprint value
;;

let schema_fingerprint_to_string (Schema_fingerprint value) = value

let make_output_requirement ~schema ~minimum_guarantee =
  { schema = Domain_schema schema
  ; source_schema_fingerprint = fingerprint_schema schema
  ; minimum_guarantee
  }
;;

let request_target_of_selected (target : Resolver.selected_target) =
  { config = target.config
  ; capabilities = target.capabilities
  ; anthropic_thinking_control = target.anthropic_thinking_control
  ; body_timeout_s = target.body_timeout_s
  ; declared_headers = target.declared_headers
  ; model_admitted = Resolver.selected_target_model_admitted target
  }
;;

let request_target_of_projection (target : Resolver.projection_target) =
  { config = target.config
  ; capabilities = target.capabilities
  ; anthropic_thinking_control = target.anthropic_thinking_control
  ; body_timeout_s = target.body_timeout_s
  ; declared_headers = target.declared_headers
  ; model_admitted = target.model_admitted
  }
;;

let validate_gemini_schema ~path schema =
  match Gemini_schema.validate ~path schema with
  | Ok () -> Ok ()
  | Error (Gemini_schema.Unsupported_keyword keyword) ->
    Error (Unsupported_schema_keyword keyword)
  | Error (Gemini_schema.Unsupported_type type_name) ->
    Error (Unsupported_schema_type type_name)
  | Error Gemini_schema.Invalid_schema -> Error Invalid_schema
;;

let schema_for_wire (target : request_target) (Domain_schema domain_schema) =
  let codec = Provider_http_codec.of_config target.config in
  match Provider_http_codec.json_schema_wire
          ~chat_dialect:target.capabilities.Caps.json_schema_dialect codec with
  | Provider_http_codec.Raw_schema -> Types.Raw_schema domain_schema
  | Provider_http_codec.Openai_named_schema ->
    Types.Named_schema
      { name = PC.structured_output_name_of_schema domain_schema
      ; schema = domain_schema
      ; strict = Some true
      ; description = None
      }
;;

let response_format (target : request_target) requirement =
  match requirement.minimum_guarantee with
  (* Json_syntax is fulfilled by the prompt plus local parser/validator, and
     is never escalated to a provider-native SCHEMA request — that stays the
     caller's explicit [Provider_schema] opt-in. JSON MODE is different: it
     enforces exactly the caller's stated requirement (syntactically valid
     JSON) at the provider, so when the target declares it and the wire can
     encode it, request it. Measured cause (2026-08-29): glm-5-turbo
     (json-mode-capable, schema-incapable) failed the librarian lane's JSON
     on 63 of 67 runs under Off — the tier existed in the capability
     vocabulary but no requirement could reach it. Local validation still
     runs either way, and the assurance stays [Json_syntax_only] because the
     caller's guarantee has not changed. *)
  | Json_syntax ->
    if
      target.capabilities.Caps.supports_response_format_json
      && Provider_http_codec.supports_json_mode
           (Provider_http_codec.of_config target.config)
    then Ok (Types.JsonMode, Json_syntax_only, None)
    else Ok (Types.Off, Json_syntax_only, None)
  | Provider_schema ->
    (match Caps.structured_output_support target.capabilities with
     | Caps.Native_json_schema ->
       let* () =
         match target.config.kind, requirement.schema with
         | PC.Gemini, Domain_schema schema -> validate_gemini_schema ~path:"$" schema
         | ( ( PC.Anthropic
             | PC.Kimi
             | PC.OpenAI_compat
             | PC.Ollama
             | PC.Glm )
           , Domain_schema _ ) -> Ok ()
       in
       let wire_schema = schema_for_wire target requirement.schema in
       Ok
         ( Types.JsonSchema wire_schema
         , Provider_schema_requested
         , Some (fingerprint_schema (Types.json_schema_to_json wire_schema)) )
     | Caps.Json_object_only | Caps.No_structured_output ->
       Error Provider_schema_unavailable)
;;

let domain_schema_instruction_text (Domain_schema schema) =
  let schema = Yojson.Safe.sort schema |> Yojson.Safe.to_string in
  Printf.sprintf
    "Return exactly one JSON value matching this JSON Schema. Do not use Markdown \
     code fences or include any explanation. JSON Schema: %s"
    schema
;;

let schema_instruction_text (requirement : output_requirement) =
  domain_schema_instruction_text requirement.schema
;;

let domain_schema (requirement : output_requirement) =
  let (Domain_schema schema) = requirement.schema in
  schema
;;

let text_json_instruction schema : Types.message =
  { origin = Types.Agent_instruction; role = Types.User
  ; content = [ Types.Text (domain_schema_instruction_text schema) ]
  ; name = None
  ; tool_call_id = None
  ; metadata = []
  }
;;

let messages_for_response_format requirement response_format messages =
  match response_format with
  (* JSON mode enforces syntax only — the provider never sees the schema, so
     the prompt must still carry it. Only a wire-level schema request
     ([JsonSchema]) makes the instruction redundant. *)
  | Types.Off | Types.JsonMode ->
    messages @ [ text_json_instruction requirement.schema ]
  | Types.JsonSchema _ -> messages
;;

let exact_config (target : request_target) response_format =
  { target.config with
    temperature = None
  ; top_p = None
  ; top_k = None
  ; min_p = None
  ; system_prompt = None
  ; enable_thinking = target.config.enable_thinking
  ; preserve_thinking = None
  ; reasoning_effort = target.config.reasoning_effort
    (* [reasoning_uncontrolled] stays as the target resolved it. Forcing it
       false took the second of the two answers a reasoning-enabling wire
       accepts away from the rows that give it: those rows name no effort
       because they ride the provider's default, and with the stance erased
       they could say neither (#37674). *)
  ; tool_stream = false
  ; tool_choice = None
  ; disable_parallel_tool_use = false
  ; response_format
    (* Exact-output calls repeat their policy and schema across independent
       requests. Responses rows with an explicit opt-out keep automatic caching
       enabled so those shared prefixes remain reusable. *)
  ; cache_system_prompt =
      (match Provider_http_codec.of_config target.config with
       | Provider_http_codec.Openai_responses ->
         target.config.cache_system_prompt
         || target.capabilities.Caps.supports_explicit_cache_opt_out
       | Provider_http_codec.Anthropic_messages
       | Provider_http_codec.Openai_chat
       | Provider_http_codec.Ollama_chat
       | Provider_http_codec.Gemini_generate_content
       | Provider_http_codec.Glm_chat -> target.config.cache_system_prompt)
  ; cache_session_key = None
  ; keep_alive = None
  ; internal_model_rotation_count = None
  ; previous_response_id = None
  ; max_concurrent_requests = None
  ; admission_priority_run_limit = None
  ; model_capabilities_override = Some target.capabilities
  }
;;

let wire_admission_error = function
  | Plan.Explicit_capability_snapshot_required -> Capability_snapshot_missing
  | Plan.Unsupported_output_contract _ -> Output_contract_unavailable
  | Plan.Unsupported_exact_cross_feature -> Cross_feature_not_allowed
  | Plan.Global_admission_not_allowed -> Global_admission_not_allowed
  | Plan.Invalid_connect_timeout _ -> Invalid_connect_timeout
  | Plan.Invalid_body_timeout _ -> Invalid_body_timeout
  | Plan.Missing_deadline { provider_id } -> Missing_deadline { provider_id }
  | Plan.Caller_supplied_header_not_allowed _ -> Caller_supplied_header_not_allowed
  | Plan.Unsupported_image_input -> Unsupported_image_input
  | Plan.Unsupported_document_input -> Unsupported_document_input
  | Plan.Unsupported_audio_input -> Unsupported_audio_input
  | Plan.Unsupported_system_prompt -> Unsupported_system_prompt
  | Plan.Provider_request_rejected refusal -> Target_request_rejected refusal
  | Plan.Request_serialization_rejected refusal -> Request_serialization_rejected refusal
;;

let token_capacity_observation (constraint_ : Serving_constraint.t) =
  { accepted_through_tokens = constraint_.observation.accepted_through
  ; rejected_from_tokens = constraint_.observation.rejected_from
  }
;;

let token_capacity_rejection = function
  | Serving_constraint.Evidence_not_yet_valid { now_unix_s; checked_at_unix_s } ->
    Capacity_evidence_not_yet_valid { now_unix_s; checked_at_unix_s }
  | Serving_constraint.Evidence_expired { now_unix_s; expires_at_unix_s } ->
    Capacity_evidence_expired { now_unix_s; expires_at_unix_s }
  | Serving_constraint.Boundary_unknown { input_tokens; accepted_through; rejected_from }
    ->
    Capacity_boundary_unknown
      { input_tokens
      ; accepted_through_tokens = accepted_through
      ; rejected_from_tokens = rejected_from
      }
  | Serving_constraint.Input_rejected { input_tokens; accepted_through; rejected_from } ->
    Capacity_input_rejected
      { input_tokens
      ; accepted_through_tokens = accepted_through
      ; rejected_from_tokens = rejected_from
      }
;;

let admission_contract ~(target : request_target) requirement =
  let* () =
    if target.model_admitted
    then Ok ()
    else
      Error
        (Wire_admission_rejected
           (Unsupported_target_model { model_id = target.config.model_id }))
  in
  let* response_format, actual_assurance, effective_schema_fingerprint =
    response_format target requirement
  in
  Ok (response_format, actual_assurance, effective_schema_fingerprint)
;;

let ready_plan
      ~(target : Resolver.selected_target)
      ~(requirement : output_requirement)
      ~actual_assurance
      ~effective_schema_fingerprint
      ~measurement
      plan
  =
  let request_body_sha256 = Plan.request_body_sha256 plan in
  let plan_fingerprint =
    Resolver.hash_parts
      [ "agent_core-exact-output-ready-plan-v2"
      ; request_body_sha256
      ; Resolver.catalog_generation_fingerprint target.generation
      ; Resolver.target_identity_fingerprint target.identity
      ; Provider_http_codec.fingerprint_tag (Plan.response_codec plan)
      ; Resolver.option_float (Plan.connect_timeout_s plan)
      ; Resolver.option_float (Plan.body_timeout_s plan)
      ]
  in
  { plan
  ; provenance =
      { source_schema_fingerprint = requirement.source_schema_fingerprint
      ; effective_schema_fingerprint
      ; actual_assurance
      ; catalog_generation = target.generation
      ; catalog_evidence = target.evidence
      ; target_identity = target.identity
      }
  ; plan_fingerprint
  ; request_body_sha256
  ; catalog_generation = target.generation
  ; catalog_evidence = target.evidence
  ; target_identity = target.identity
  ; measurement
  }
;;

let project_request_body ~target ~messages requirement =
  let target = request_target_of_projection target in
  let* response_format, _, _ = admission_contract ~target requirement in
  let messages = messages_for_response_format requirement response_format messages in
  let config = exact_config target response_format in
  match
    Plan.preflight
      ~config
      ~declared_headers:target.declared_headers
      ~messages
      ~body_timeout_s:target.body_timeout_s
      ~anthropic_thinking_control:target.anthropic_thinking_control
  with
  | Ok preflight -> Ok { actual_bytes = Plan.preflight_request_body_bytes preflight }
  | Error error -> Error (Wire_admission_rejected (wire_admission_error error))
;;

let admit ~target ~messages requirement =
  let request_target = request_target_of_selected target in
  let* response_format, actual_assurance, effective_schema_fingerprint =
    admission_contract ~target:request_target requirement
  in
  let messages = messages_for_response_format requirement response_format messages in
  let* preflight =
    Plan.preflight
      ~config:(exact_config request_target response_format)
      ~declared_headers:request_target.declared_headers
      ~messages
      ~body_timeout_s:request_target.body_timeout_s
      ~anthropic_thinking_control:request_target.anthropic_thinking_control
    |> Result.map_error (fun error ->
      Wire_admission_rejected (wire_admission_error error))
  in
  let* plan =
    Plan.finalize_unmeasured preflight
    |> Result.map_error (function
      | Plan.Token_measurement_required constraint_ ->
        Wire_admission_rejected
          (Token_measurement_required (token_capacity_observation constraint_))
      | Plan.Measured_request_mismatch -> Wire_admission_rejected Measured_request_mismatch)
  in
  Ok
    (ready_plan
       ~target
       ~requirement
       ~actual_assurance
       ~effective_schema_fingerprint
       ~measurement:
         { dispatch = Flow_admission.No_measurement_dispatch
         ; outcome = Flow_admission.Measurement_not_required
         }
       plan)
;;

let admit_candidate_request
      ~net
      ~clock
      ~on_measurement_receipt
      ~before_measurement_dispatch
      ~on_measurement_terminal
      ~target
      ~messages
      requirement
  =
  let request_target = request_target_of_selected target in
  let* response_format, actual_assurance, effective_schema_fingerprint =
    admission_contract ~target:request_target requirement
    |> Result.map_error (fun error ->
      Flow_request_admission_failed
        ( error
        , { dispatch = Flow_admission.No_measurement_dispatch
          ; outcome = Flow_admission.Measurement_local_invalid
          } ))
  in
  let messages = messages_for_response_format requirement response_format messages in
  let* preflight =
    Plan.preflight
      ~config:(exact_config request_target response_format)
      ~declared_headers:request_target.declared_headers
      ~messages
      ~body_timeout_s:request_target.body_timeout_s
      ~anthropic_thinking_control:request_target.anthropic_thinking_control
    |> Result.map_error (fun error ->
      Flow_request_admission_failed
        ( Wire_admission_rejected (wire_admission_error error)
        , { dispatch = Flow_admission.No_measurement_dispatch
          ; outcome = Flow_admission.Measurement_local_invalid
          } ))
  in
  match
    Flow_admission.admit
      ~net
      ~clock
      ~now_unix_s:(fun () -> int_of_float (Unix.gettimeofday ()))
      ~on_measurement_receipt
      ~before_measurement_dispatch
      ~on_measurement_terminal
      preflight
  with
  | Flow_admission.Admitted { plan; measurement } ->
    Ok
      (ready_plan
         ~target
         ~requirement
         ~actual_assurance
         ~effective_schema_fingerprint
         ~measurement
         plan)
  | Flow_admission.Rejected { cause; measurement } ->
    let constraint_ = Plan.serving_constraint preflight in
    let error =
      match cause with
      | Flow_admission.Serving_evidence_rejected reason ->
        Measured_serving_constraint_rejected (token_capacity_rejection reason)
      | Flow_admission.Context_admission_rejected error ->
        (match error with
         | Prepared_completion_request.Context_limit_unknown _ ->
           Context_limit_unavailable
         | Prepared_completion_request.Invalid_context_limit _ -> Invalid_context_limit
         | Prepared_completion_request.Output_reservation_unknown _ ->
           Output_reservation_unavailable
         | Prepared_completion_request.Context_window_exceeded fit ->
           Measured_context_window_exceeded fit
         | Prepared_completion_request.Serving_constraint_rejected { reason; _ } ->
           Measured_serving_constraint_rejected (token_capacity_rejection reason))
      | Flow_admission.Measurement_rejected (Flow_admission.Unsupported_failure _) ->
        (match constraint_ with
         | Some constraint_ ->
           Token_measurement_required (token_capacity_observation constraint_)
         | None -> Token_measurement_failed)
      | Flow_admission.Measurement_rejected
          ( Flow_admission.Transport_failure _
          | Flow_admission.Invalid_response_failure _
          | Flow_admission.Output_token_resolution_failure _
          | Flow_admission.Invalid_request_failure _ ) -> Token_measurement_failed
      | Flow_admission.Plan_finalization_rejected error ->
        (match error with
         | Plan.Token_measurement_required constraint_ ->
           Token_measurement_required (token_capacity_observation constraint_)
         | Plan.Measured_request_mismatch -> Measured_request_mismatch)
    in
    Error (Flow_request_admission_failed (Wire_admission_rejected error, measurement))
  | Flow_admission.Measurement_operation_start_failed detail ->
    Error (Flow_request_measurement_start_failed detail)
  | Flow_admission.Before_measurement_dispatch_failed { receipt; cause } ->
    Error (Flow_request_before_measurement_dispatch_failed (receipt, cause))
  | Flow_admission.Measurement_terminal_callback_failed { receipt; cause } ->
    Error (Flow_request_measurement_terminal_callback_failed (receipt, cause))
;;

let plan_provenance (ready : ready_plan) = ready.provenance
let plan_fingerprint (ready : ready_plan) = ready.plan_fingerprint
let connect_timeout_s (ready : ready_plan) = Plan.connect_timeout_s ready.plan
let body_timeout_s (ready : ready_plan) = Plan.body_timeout_s ready.plan
