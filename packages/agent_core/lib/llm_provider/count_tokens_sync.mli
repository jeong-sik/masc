(** Synchronous provider-native input-token count transport.

    This module owns endpoint selection, request construction dispatch, and
    transport execution for input-token counting — the pieces that
    {!Input_token_count} deliberately keeps outside its decoding boundary.

    @stability Internal *)

(** Endpoint for an Anthropic-compatible Messages count-tokens call: inserts
    [/count_tokens] after the configured request path, preserving any query
    string carried by custom or proxy configurations. *)
val count_tokens_url : Provider_config.t -> string

(** The Gemini [countTokens] body for the request {!Backend_gemini.build_request}
    builds from [messages] and [tools]. A Vertex AI publisher base URL
    ({!Vertex_endpoint.parse_base_url}) gets a top-level [CountTokensRequest]
    holding [contents], [systemInstruction], [tools] and [generationConfig];
    any other base URL gets the Gemini Developer API shape,
    [{"generateContentRequest": {"model": "models/<model_id>", ...}}]. *)
val gemini_count_tokens_body
  :  target:Complete_sampling.gemini_target
  -> config:Provider_config.t
  -> messages:Types.message list
  -> tools:Yojson.Safe.t list
  -> (string, Http_error.http_error) result

(** Exact provider-owned measurement of one fully prepared completion request.

    The caller supplies the immutable {!Llm_transport.completion_request} that
    reached its transport boundary, after Agent turn hooks, tool projection,
    and caller-owned message projection. The input count uses the provider's
    native count endpoint. The output receipt is resolved from the same config.
    An already-prepared policy snapshot is reused; a direct caller gets one
    snapshot for both input projection and output-token resolution.

    This is a lower-level transport-adapter primitive. Application callers
    must not reconstruct a completion request to call it: final Agent-level
    fit admission must measure the same opaque prepared request that it later
    dispatches. This function neither dispatches nor returns that artifact, so
    its receipt alone does not prove a later dispatch reused the measured
    request value.

    Unsupported provider protocols fail before I/O. No character estimate,
    context-window fallback, fit policy, retry, or truncation is performed.

    The call is bounded only when [timeout_s] is explicitly supplied;
    enforcing it also requires [clock], mirroring {!Http_client.post_sync}. *)
type completion_request_measurement = private
  { input_count : Input_token_count.count
  ; output_token_receipt : Types.output_token_receipt
  }

type completion_request_error =
  | Input_count_failed of Input_token_count.error
  | Output_token_resolution_failed of Types.required_output_token_error
  | Invalid_completion_request of string

(** Whether AGENT_CORE has an exact provider-native measurement adapter for this
    request configuration. This is the support SSOT used by both measurement
    dispatch and Agent admission routing. *)
val supports_completion_request_measurement : Provider_config.t -> bool

type dispatch
(** A caller-owned, monotone record of one or more native count POSTs.
    Set after connection and final admission, just before the HTTP call.
    Independent of serialization, result, retries and completion transport. *)

val create_dispatch : unit -> dispatch
val was_dispatched : dispatch -> bool

val measure_completion_request
  :  ?count_dispatch:dispatch
  -> ?connection_cache:Http_connection.cache
  -> ?clock:_ Eio.Time.clock
  -> ?timeout_s:float
  -> net:[ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t
  -> Llm_transport.completion_request
  -> (completion_request_measurement, completion_request_error) result
