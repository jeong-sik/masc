(** SSE event parsing and synthetic event emission.

    Pure functions operating on {!Llm_provider.Types}. No agent_core coupling.
    The streaming HTTP client (create_message_stream) remains in agent_core. *)

open Types

let parse_sse_event event_type raw = Some (Anthropic_stream.parse_event event_type raw)
let parse_sse_events event_type raw = Anthropic_stream.parse_events event_type raw

(* Agent Core contract: TTFT classification — distinguishes prelude events
   ([MessageStart], a [ContentBlockStart] that carries no content, [Ping])
   from the first generated content. Capture point in [Complete_stream] uses this
   to fill [Streaming_summary.ttft_ms] and to end the first-event budget. *)
let sse_event_is_first_token_signal (e : sse_event) : bool =
  let non_empty s = String.length s > 0 in
  match e with
  | ContentBlockDelta { delta = TextDelta s | TextSnapshot s; _ } -> non_empty s
  | ContentBlockDelta { delta = ThinkingDelta s | ThinkingSnapshot s; _ } -> non_empty s
  | ContentBlockDelta { delta = ReasoningDetailsDelta { reasoning_content; details }; _ }
    ->
    (match reasoning_content with
     | Some s when non_empty s -> true
     | Some _ | None -> details <> [])
  | ContentBlockDelta { delta = InputJsonDelta s | InputJsonSnapshot s; _ } -> non_empty s
  | ContentBlockDelta { delta = MediaDelta { source; _ }; _ } ->
    non_empty (Types.media_source_payload source)
  (* A redacted thinking block is generated content the caller receives
     ([Types.RedactedThinking]): the model has produced, so the first-event
     wait is over and TTFT is measured to it. Anthropic delivers the whole
     block in its [content_block_start], with the payload in [tool_id]. *)
  | ContentBlockStart { content_type = "redacted_thinking"; tool_id = Some data; _ } ->
    not (Api_common.string_is_blank data)
  | ContentBlockDelta { delta = RedactedThinkingSnapshot data; _ } -> non_empty data
  | ContentBlockDelta { delta = ThinkingSignatureDelta _; _ } -> false
  | MessageStart _
  | ContentBlockStart _
  | ContentBlockStop _
  | MessageDelta _
  | MessageStop
  | InlineContentReplay _ | ResponsesOutputItems _ | PromptProgress _ | Ping
  | SSEError _
  | NDJSONError _
  | SSEParseFailed _
  | SSEUndeclaredReasoningMember _
  | NDJSONParseFailed _
  | SSEUnknownEventType _
  | SSEUnsupportedPart _
  | SSEUnsupportedResponse _
  | Connected
  | Timeout _
  | StreamIncomplete _ -> false
;;

let sse_event_is_deliverable_progress_signal (e : sse_event) : bool =
  let non_empty s = String.length s > 0 in
  match e with
  | ContentBlockDelta { delta = TextDelta s | TextSnapshot s; _ } -> non_empty s
  | ContentBlockDelta { delta = InputJsonDelta s | InputJsonSnapshot s; _ } -> non_empty s
  | ContentBlockDelta { delta = MediaDelta { source; _ }; _ } ->
    non_empty (Types.media_source_payload source)
  | ContentBlockStart { content_type = "tool_use"; _ } -> true
  | ContentBlockDelta { delta = ThinkingSignatureDelta _; _ }
  | ContentBlockDelta { delta = RedactedThinkingSnapshot _; _ }
  | ContentBlockDelta { delta = (ThinkingDelta _ | ThinkingSnapshot _); _ }
  | ContentBlockDelta { delta = ReasoningDetailsDelta _; _ }
  | MessageStart _
  | ContentBlockStart _
  | ContentBlockStop _
  | MessageDelta _
  | MessageStop
  | InlineContentReplay _ | ResponsesOutputItems _ | PromptProgress _ | Ping
  | SSEError _
  | NDJSONError _
  | SSEParseFailed _
  | SSEUndeclaredReasoningMember _
  | NDJSONParseFailed _
  | SSEUnknownEventType _
  | SSEUnsupportedPart _
  | SSEUnsupportedResponse _
  | Connected
  | Timeout _
  | StreamIncomplete _ -> false
;;

let emit_synthetic_events = Synthetic_stream.emit

(** {1 OpenAI-compatible SSE Streaming}

    {!Openai_stream} turns each {!Openai_wire.openai_chunk} into stream events
    with a request-local {!openai_stream_state}, defined in
    {!Openai_stream_state}. *)

(* [streaming.mli] exports the state as an abstract type. *)
type openai_stream_state = Openai_stream_state.openai_stream_state

let create_openai_stream_state = Openai_stream_state.create_openai_stream_state
let openai_chunk_to_events = Openai_stream.openai_chunk_to_events
let openai_sse_parse_result_to_events = Openai_stream.openai_sse_parse_result_to_events

(** {1 OpenAI Responses API SSE Streaming}

    {!Responses_stream} turns one Responses API payload into stream events and
    keeps the block state in {!openai_stream_state}. *)

let responses_sse_to_events = Responses_stream.responses_sse_to_events

(** {1 Error Bodies Without an SSE Payload} *)

(* A 200 response the transport accepted as SSE but whose body carries no
   [data:] payload at all: some providers and gateways answer with a bare
   JSON error object instead of an event stream. Read the envelope the same
   way an in-stream chunk would, so the declared status (429/5xx) reaches
   retry classification instead of surfacing as an incomplete stream. [None]
   keeps the caller's previous behaviour for anything that is not an error
   envelope. *)
let sse_error_event_of_bodiless_body ~raw body =
  match Json_util.from_string_bounded_exn body with
  | exception (Yojson.Json_error _ | Invalid_argument _) -> None
  | (`Assoc _ as json) ->
    (match
       Option.bind
         (Json_util.assoc_member_opt "error" json)
         Openai_error_envelope.of_error_value
     with
     | None -> None
     | Some envelope ->
       Some
         (Types.SSEError
            { message = envelope.message
            ; error_type = envelope.error_type
            ; provider_status = envelope.provider_status
            ; report = envelope.report
            ; raw
            }))
  | (`List _ | `String _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null) -> None
;;

(** {1 Gemini SSE Streaming}

    {!Gemini_wire} reads one payload into a {!Gemini_wire.gemini_chunk}.
    {!Gemini_stream} turns that chunk into stream events and keeps the block
    state in {!openai_stream_state}. *)

type gemini_chunk_to_events_error = Gemini_stream.gemini_chunk_to_events_error =
  { reason : string }

let gemini_chunk_to_events = Gemini_stream.gemini_chunk_to_events

(** {1 Ollama NDJSON Streaming}

    {!Ollama_wire} reads each NDJSON line into an {!Ollama_wire.ollama_chunk}.
    {!Ollama_stream} converts it to {!sse_event} list. *)

let ollama_chunk_to_events = Ollama_stream.ollama_chunk_to_events
