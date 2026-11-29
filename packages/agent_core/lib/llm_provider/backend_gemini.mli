(** Gemini native API request building and response parsing.

    Uses the Gemini [contents/parts] wire format instead of the
    OpenAI-compatible [/chat/completions] wrapper.  Enables native
    thinking (thinkingConfig), function calling, and multimodal input.

    Pure functions operating on {!Llm_provider.Types}.

    @since 0.72.0

    @stability Internal
    @since 0.93.1 *)
(** [tools_present] is the effective outgoing tools-array presence. Omission
    describes a request without tools; sizing callers must pass the same fact
    as serialization. *)
val project_history
  :  ?tools_present:bool
  -> Provider_config.t
  -> 'source Types.message_with list
  -> ('source Reasoning_history_projection.projection, Reasoning_history_projection.error) result
(** The history after document/audio admission and reasoning replay policy:
    documents and audio the model cannot receive are replaced with explicit
    omission text before function-response-parts projection, and reasoning
    blocks the codec or replay policy excludes are gone. Image capability
    projection still belongs to request building.

    Exported so a caller that must size a request before building it asks the
    same function the wire does, rather than keeping a second opinion about
    which blocks survive. Pure — the diagnostic [observe] belongs to whoever
    dispatches. *)


exception Gemini_api_error of string

type request_artifact

val request_json : request_artifact -> Yojson.Safe.t
(** The request tree. {!Complete_common} writes the wire bytes from it once,
    with any streaming fields, so no caller encodes and parses it again. *)

val request_payload : request_artifact -> string
(** [Yojson.Safe.to_string] of {!request_json}, encoded on every call. *)
val request_output_token_receipt : request_artifact -> Types.output_token_receipt

(** Static request prefix eligible for Gemini explicit [cachedContents]
    materialization ([systemInstruction], [tools], and [toolConfig]). *)
type cacheable_prefix =
  { system_instruction : Yojson.Safe.t option
  ; tools_json : Yojson.Safe.t option
  ; tool_config_json : Yojson.Safe.t option
  }

(** Extract the canonical [systemInstruction], [tools], and [toolConfig] JSON
    fragments that {!build_request_artifact} would emit for [config],
    [messages], and [tools], applying the same history projection and media
    degradation steps. [toolConfig] is omitted ([None]) whenever [tools] is
    empty, matching the Gemini REST API contract. Returns [Error reason]
    instead of raising on invalid history/tool-result projections. *)
val extract_cacheable_prefix_result
  :  config:Provider_config.t
  -> messages:Types.message list
  -> ?tools:Yojson.Safe.t list
  -> unit
  -> (cacheable_prefix, string) result

(** Raising convenience wrapper around {!extract_cacheable_prefix_result}. *)
val extract_cacheable_prefix
  :  config:Provider_config.t
  -> messages:Types.message list
  -> ?tools:Yojson.Safe.t list
  -> unit
  -> cacheable_prefix

val build_request_artifact
  :  ?stream:bool
  -> ?cached_content:string
  -> config:Provider_config.t
  -> messages:Types.message list
  -> ?tools:Yojson.Safe.t list
  -> unit
  -> request_artifact

(** Build a Gemini [generateContent] request body from {!Provider_config.t}.
    When [cached_content] is [Some resource_name], emits ["cachedContent"] and
    omits ["systemInstruction"], ["tools"], and ["toolConfig"] as required by
    the Gemini API. URL construction is handled by {!Complete}; this function
    only produces the body. *)
val build_request
  :  ?stream:bool
  -> ?cached_content:string
  -> config:Provider_config.t
  -> messages:Types.message list
  -> ?tools:Yojson.Safe.t list
  -> unit
  -> string

(** {!build_request_artifact} with its refusals as a value. [Error] carries
    the reason when the config cannot be expressed or the history cannot be
    lowered to Gemini parts (for example a [thoughtSignature] carrier whose
    adjacent block is a different signable part). A [thoughtSignature] carrier
    whose target block is gone, or whose adjacent block is not a signable
    part, is dropped with a warning so the request still dispatches. Nothing
    is sent in the [Error] case, so callers report it as a local request
    refusal, not as a provider response.
    @since 0.234.0 *)
val build_request_artifact_result
  :  ?stream:bool
  -> ?cached_content:string
  -> config:Provider_config.t
  -> messages:Types.message list
  -> ?tools:Yojson.Safe.t list
  -> unit
  -> (request_artifact, string) result

(** Parse a Gemini [generateContent] response JSON into {!Types.api_response}. *)
val parse_response : Yojson.Safe.t -> Types.api_response

(** Map the Gemini [finishReason] vocabulary to the canonical stop reason.
    Only a normal [STOP] with a complete function-call block becomes
    {!Types.StopToolUse}; token truncation and documented policy filters keep
    their terminal meaning even when a function-call block is present. Unknown
    or malformed terminal reasons remain [Unknown] and are never promoted to
    executable tool authority. Shared by sync and streaming response paths. *)
val stop_reason_of_finish_reason : has_tool_use:bool -> string -> Types.stop_reason

(** Opaque carrier payload for Gemini [thoughtSignature] values attached to
    function-call parts. Provider request builders can preserve this through
    {!Types.RedactedThinking} without widening the public [ToolUse] type. *)
val gemini_thought_signature_payload
  :  tool_use_id:string
  -> thought_signature:string
  -> string

(** Exact Gemini response-part kind targeted by an adjacent opaque
    [thoughtSignature] carrier. The carrier and target stay adjacent through
    history replay. A carrier whose adjacent block is a different signable
    part fails closed in the request builder; a carrier whose target block
    is gone, or whose adjacent block is not a signable part, is dropped with
    a warning so the request still dispatches.
    @since 0.211.3 *)
type gemini_part_signature_target =
  | Gemini_text_part
  | Gemini_thought_part
  | Gemini_image_part
  | Gemini_audio_part
  | Gemini_document_part

(** Opaque carrier payload for a Gemini [thoughtSignature] attached to the
    immediately following text or thought part.
    @since 0.211.3 *)
val gemini_part_thought_signature_payload
  :  target:gemini_part_signature_target
  -> thought_signature:string
  -> string

(** Decode an optional Gemini wire [thoughtSignature]. Missing/null returns
    [None]; blank or non-string values fail closed with {!Gemini_api_error}.
    Shared by synchronous and streaming response paths.
    @since 0.211.4 *)
val thought_signature_of_part : Yojson.Safe.t -> string option

(** Decode a Gemini [inlineData] object to its closed replay target and AGENT_CORE
    media block. Missing/blank fields and malformed MIME types fail closed.
    Shared by synchronous and streaming response paths.
    @since 0.211.4 *)
val media_content_block_of_inline_data
  :  Yojson.Safe.t
  -> gemini_part_signature_target * Types.content_block

(** Extract [contents] and optional [systemInstruction] from already admitted
    messages. Native media inside function responses requires the exact
    model's explicit declaration; direct input support alone does not imply it.
    Undeclared document/audio tool media must be projected before this codec.
    The existing labelled image followup remains available when native parts
    are not declared. *)
val contents_of_messages_result :
  supports_function_response_parts:bool ->
  Types.message list -> (Yojson.Safe.t list * Yojson.Safe.t option, string) result

val contents_of_messages :
  supports_function_response_parts:bool ->
  Types.message list -> Yojson.Safe.t list * Yojson.Safe.t option
