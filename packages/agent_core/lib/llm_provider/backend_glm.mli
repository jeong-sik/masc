(** ZhipuAI Glm native backend.

    Uses OpenAI-compatible wire format with Glm-specific extensions:
    - [thinking] parameter: [{"type":"enabled"}], with [clear_thinking] only
      when the row declares [preserve_thinking]
    - [reasoning_content] in response and streaming delta
    - String error codes (e.g., ["1305"])

    Auth: Bearer token from API key directly, or JWT generated from
    [{id}.{secret}] format keys (JWT requires [digestif], not yet added).

    Ref: docs.z.ai/api-reference/llm/chat-completion

    @since 0.83.0

    @stability Internal
    @since 0.93.1 *)

open Types

(** Semantic classification of a Glm API error from its documented code. *)
type glm_error_class =
  | Glm_quota_exceeded
  | Glm_rate_limited
  | Glm_auth_error
  | Glm_server_error
  | Glm_invalid_request
  | Glm_context_overflow
  (** agent-core boundary: code 1261 "Prompt exceeds max length" — the request
        exceeded the model context window. *)

type glm_error_origin =
  | Provider_response
  | Response_parse

type glm_error =
  { code : string option
  ; message : string
  ; error_class : glm_error_class option
  ; origin : glm_error_origin
  }

exception Glm_api_error of glm_error

type request_artifact

val request_json : request_artifact -> Yojson.Safe.t
(** The request tree. {!Complete_common} writes the wire bytes from it once,
    with any streaming fields, so no caller encodes and parses it again. *)

val request_payload : request_artifact -> string
(** [Yojson.Safe.to_string] of {!request_json}, encoded on every call. *)
val request_output_token_receipt : request_artifact -> Types.output_token_receipt

(** Classify a documented Glm error code into a semantic class.
    Returns [None] for undocumented codes so callers can preserve the HTTP
    status or surface a provider-reported error instead of inventing
    {!Glm_invalid_request}. *)
val classify_glm_error : code:string -> glm_error_class option

(** True iff [code] is one of the documented Z.AI / GLM quota / arrears /
    exhausted-plan error codes classified as {!Glm_quota_exceeded}. Use with
    a response identified as GLM by its codec. *)
val is_quota_code : string -> bool

(** True iff [code] is a documented Z.AI / GLM context-overflow error code
    classified as {!Glm_context_overflow} (code ["1261"]). Use with a response
    identified as GLM by its codec. *)
val is_context_overflow_code : string -> bool

(** Map a Glm error class to the equivalent HTTP status code.
    Used by complete.ml to normalize provider-specific codes
    into the shared HTTP error path. *)
val http_code_of_glm_error_class : glm_error_class -> int

(** Parse glm's structured error envelope from a raw response body.
    [None] when the body is not JSON or carries no error object. Every seam
    reads a non-200 rejection by its documented [code] field through
    {!Complete_common.provider_refusal}, before provider identity is erased
    (agent-core boundary). *)
val check_glm_error : string -> glm_error option

(** The typed failure a GLM provider error is promoted to, or [None] when its
    class keeps the HTTP path. [Glm_context_overflow] becomes
    [Context_overflow], [Glm_quota_exceeded] becomes [Hard_quota] carrying
    [retry_after], the wait the response itself stated (its [Retry-After]
    header or body hint), [None] when it stated none. The sync and stream
    completion seams and the Exact_output execution seam all read GLM
    envelopes through this one rule, so the same body is classified the same
    way on every path. *)
val provider_failure_of_glm_error
  :  retry_after:float option
  -> glm_error
  -> Http_client.http_error option

(** Build a Glm chat completion request body.
    Delegates to {!Backend_openai.build_request} and injects
    Glm-specific [thinking] parameter when [enable_thinking] is set. *)
val build_request
  :  ?stream:bool
  -> config:Provider_config.t
  -> messages:message list
  -> ?tools:Yojson.Safe.t list
  -> unit
  -> string

val build_request_artifact
  :  ?stream:bool
  -> config:Provider_config.t
  -> messages:message list
  -> ?tools:Yojson.Safe.t list
  -> unit
  -> request_artifact

(** Parse a Glm chat completion response into the typed parse outcome.
    Handles Glm-specific string error codes and extracts [reasoning_content]
    as a {!Types.Thinking} content block.

    Malformed JSON and GLM provider errors (documented string codes) raise
    {!Glm_api_error}. A blank-content 200 is returned as
    [Error (Backend_openai_parse.Empty_completion _)] carrying the typed
    [stop_reason], so the caller can route an overflow empty turn to the
    shared empty-completion overflow classifier rather than dropping the
    stop_reason (agent-core boundary). *)
val parse_response_result
  :  ?content_inline_reasoning:Capabilities.content_inline_reasoning
  -> string
  -> (api_response, Backend_openai_parse.parse_error) result

val parse_response_with_json
  :  ?content_inline_reasoning:Capabilities.content_inline_reasoning
  -> string
  -> (Yojson.Safe.t * api_response, Backend_openai_parse.parse_error) result

(** Extract [reasoning_content] from Glm response body and prepend
    as a {!Types.Thinking} content block to the parsed response. *)
val extract_reasoning_content : api_response -> string -> api_response

(** Parse a GLM SSE streaming chunk using the resolved typed reasoning
    dialect. Delegates to {!Openai_wire.parse_openai_sse_chunk}. *)
val parse_stream_chunk
  :  streaming_reasoning:Reasoning_dialect.streaming_reasoning
  -> string
  -> Openai_wire.openai_sse_parse_result
