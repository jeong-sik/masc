(** Private immutable exact-output execution plan.

    Admission freezes the provider codec, URL, final application headers,
    serialized body bytes, deadlines, and output contract. Execution receives
    no config or prepared request from which those values could be recomputed. *)

type t
type fingerprint
type preflight

type binding_observation = private
  { provider_id : string option
  ; model_id : string
  ; provider_kind : Provider_config.provider_kind
  ; endpoint : string
  }
(** Credential-free identity and HTTP endpoint. The endpoint is the actual
    synchronous generation URL with userinfo, query and fragment removed.
    It is a request binding, not evidence of dispatch or remote health. *)

val binding_of_config : Provider_config.t -> binding_observation
(** Pure projection using the same URL construction as preflight. *)

val binding_observation : t -> binding_observation
(** The original frozen wire's binding; never rereads a catalog. *)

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
      (** No body timeout is declared. The connect timeout ends at the
          response headers, so without a body timeout the response body is
          read with no deadline. Every exact wire must declare one.
          [provider_id] is the config's provider, so the refusal can name
          whose declaration is missing; [None] when the config names none. *)
  | Caller_supplied_header_not_allowed of string
  | Unsupported_image_input
  | Unsupported_document_input
  | Unsupported_audio_input
  | Unsupported_system_prompt
  | Provider_request_rejected of Http_client.http_error
  | Request_serialization_rejected of Http_client.http_error

type finalization_error =
  | Token_measurement_required of Serving_constraint.t
  | Measured_request_mismatch

type json_validation_provenance =
  | Json_syntax_validated
  | Provider_schema_requested_client_validation_required

(** Every exact plan asks for JSON, so every normalized answer is a JSON
    value. Under [Off] the prompt asked for it and it is read locally. *)
type normalized_output =
  { value : Yojson.Safe.t
  ; validation : json_validation_provenance
  }

(** The provider's typed stop reason for an answer that ended without one
    structured output. [Types.MaxTokens] and [Types.ContextWindowExceeded] are
    not here: they are {!Output_limit_stopped} and {!Window_stopped}. *)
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

(** What an answer stopped at the context window carried. *)
type window_output =
  | No_output
      (** The empty answer: {!Complete_common.has_no_output}, the reading
          every completion consumer uses. *)
  | Partial_output  (** At least one content block. *)

val stop_reason_of_incomplete_stop : incomplete_stop -> Types.stop_reason

type output_normalization_error =
  | Output_limit_stopped  (** The provider typed a stop at max tokens. *)
  | Window_stopped of window_output
      (** The provider typed a stop at the context window. *)
  | Incomplete_structured_response of incomplete_stop
  | Missing_structured_text
  | Ambiguous_structured_text of int
  | Unexpected_structured_content
  | Invalid_json of string

(** Run every pure exact-output contract check and freeze the final generation
    request before any provider-native token measurement can dispatch. The
    body deadline is required here: when it is absent preflight fails with
    {!Missing_deadline}, whether or not a connect deadline is declared, so the
    response body is never read without a deadline. The
    header budget may be caller-supplied; see {!Caller_supplied_header_not_allowed}.
    [declared_headers] are the target binding's own request headers; they are
    frozen after the auth headers and before [Content-Type]/[Content-Length],
    and the plan fingerprint covers them. *)
(** Resolve credentials once and freeze them with the request. A delayed plan
    does not renew expiring credentials during execution, because that would
    invalidate its fingerprint. Callers must prepare a new plan when fresh
    credentials are required. *)
val preflight
  :  config:Provider_config.t
  -> declared_headers:Exact_output_declared_headers.t
  -> messages:Types.message list
  -> body_timeout_s:float option
  -> anthropic_thinking_control:Capabilities.anthropic_thinking_control option
  -> (preflight, output_admission_error) result

(** The exact opaque request frozen into [preflight]. Measurement must consume
    this value rather than reconstructing a request. *)
val prepared_request : preflight -> Prepared_completion_request.t

(** Rebuild the provider-native count-tokens request from the frozen
    [preflight]. Fails only when that reconstruction is itself rejected, via
    {!Exact_output_count_tokens.completion_request_error}. *)
val measurement_request
  :  preflight
  -> ( Exact_output_count_tokens.exact_completion_measurement_request
       , Exact_output_count_tokens.completion_request_error )
       result

(** The serving constraint observed when the body was frozen, if any. *)
val serving_constraint : preflight -> Serving_constraint.t option
(** The connect budget declared for the wire, if any. It is optional; see
    {!preflight}. *)
val preflight_connect_timeout_s : preflight -> float option
(** The body budget declared for the wire. Preflight refuses a wire without
    one, so an admitted preflight always carries [Some]; see {!preflight}. *)
val preflight_body_timeout_s : preflight -> float option
val preflight_request_body_sha256 : preflight -> string
val preflight_request_body_bytes : preflight -> int

val resolve_context_limit
  :  preflight
  -> (int, Prepared_completion_request.fit_error) result

(** Produce the generation plan from an unmeasured preflight. Fails via
    {!finalization_error}: {!Token_measurement_required} when the frozen
    request belongs to a contract that demands a provider-native measurement
    first, {!Measured_request_mismatch} otherwise. *)
val finalize_unmeasured : preflight -> (t, finalization_error) result

(** Attach token admission only when it belongs to the request owned by this
    preflight. The frozen generation body is never serialized again. The same
    two failure constructors as {!finalize_unmeasured} apply. *)
val finalize_measured
  :  preflight
  -> Prepared_completion_request.admitted
  -> (t, finalization_error) result

(** Freeze the fingerprint used to detect drift between the plan and any
    later execution evidence. *)
val fingerprint : t -> fingerprint
val response_format : t -> Types.response_format
val request_body_sha256 : t -> string
(** The request parsed when the plan was frozen. A binding whose URL or
    headers cannot be sent is refused as [Provider_request_rejected] before it
    becomes a plan. *)
val generation_dispatch : t -> Generation_dispatch.attempt option
val dispatch_request : t -> Http_client.validated_sync_request
(** The frozen body bytes, whose digest is {!request_body_sha256}. Dispatch
    sends {!dispatch_request}; this is what a reader inspects. *)
val request_body : t -> string
val response_codec : t -> Provider_http_codec.t
val provider_kind : t -> Provider_config.provider_kind
val connect_timeout_s : t -> float option
val body_timeout_s : t -> float option

(** Decode and normalize the provider response against the frozen output
    contract. Fails via {!output_normalization_error} — {!Invalid_json} when
    the body is not the JSON the contract asked for, the structured-text
    constructors when the decoded shape does not match it. *)
val normalize
  :  t
  -> Types.api_response
  -> (normalized_output, output_normalization_error) result
