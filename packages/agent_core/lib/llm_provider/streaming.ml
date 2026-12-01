(** SSE event parsing and synthetic event emission.

    Pure functions operating on {!Llm_provider.Types}. No agent_core coupling.
    The streaming HTTP client (create_message_stream) remains in agent_core. *)

open Types

let parse_sse_event event_type raw = Some (Anthropic_stream.parse_event event_type raw)
let parse_sse_events = Anthropic_stream.parse_events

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
  | InlineContentReplay _ | ResponsesOutputItems _ | Ping
  | SSEError _
  | NDJSONError _
  | SSEParseFailed _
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
  | InlineContentReplay _ | ResponsesOutputItems _ | Ping
  | SSEError _
  | NDJSONError _
  | SSEParseFailed _
  | NDJSONParseFailed _
  | SSEUnknownEventType _
  | SSEUnsupportedPart _
  | SSEUnsupportedResponse _
  | Connected
  | Timeout _
  | StreamIncomplete _ -> false
;;

(** Emit synthetic SSE events from a complete [api_response].
    Used as fallback for non-Anthropic providers that don't support SSE.

    An unreadable tool call is emitted as the tool block it was on the wire,
    at its [tool_use_ordinal] among the tool calls, with its argument text as a
    snapshot. A consumer that counts tool blocks then sees what a stream would
    have shown it, and the accumulator classifies the call again on its own. *)
let emit_synthetic_events (response : api_response) on_event =
  on_event
    (MessageStart { id = response.id; model = response.model; usage = response.usage });
  let unreadable =
    List.stable_sort
      (fun (a : unreadable_tool_use) b -> Int.compare a.tool_use_ordinal b.tool_use_ordinal)
      response.unreadable_tool_uses
  in
  let emit_unreadable index (call : unreadable_tool_use) =
    on_event
      (ContentBlockStart
         { index
         ; content_type = "tool_use"
         ; tool_id = Some call.tool_use_id
         ; tool_name = Some call.tool_name
         });
    on_event (ContentBlockDelta { index; delta = InputJsonSnapshot call.arguments });
    on_event (ContentBlockStop { index })
  in
  let emit_content index block =
    let content_type, tool_id, tool_name =
      match block with
      | Text _ -> "text", None, None
      | Thinking _ -> "thinking", None, None
      | ReasoningDetails _ -> "reasoning_details", None, None
      | ToolUse { id; name; _ } -> "tool_use", Some id, Some name
      | Image _ -> "image", None, None
      | Document _ -> "document", None, None
      | Audio _ -> "audio", None, None
      | RedactedThinking data -> "redacted_thinking", Some data, None
      | ToolReference _ | ToolResult _ -> "text", None, None
    in
    on_event (ContentBlockStart { index; content_type; tool_id; tool_name });
    (match block with
     | Text s -> on_event (ContentBlockDelta { index; delta = TextDelta s })
     | Thinking { content; signature } ->
       on_event (ContentBlockDelta { index; delta = ThinkingDelta content });
       (match signature with
        | Some s ->
          on_event (ContentBlockDelta { index; delta = ThinkingSignatureDelta s })
        | None -> ())
     | ReasoningDetails { reasoning_content; details } ->
       on_event
         (ContentBlockDelta
            { index; delta = ReasoningDetailsDelta { reasoning_content; details } })
     | ToolUse { input; _ } ->
       on_event
         (ContentBlockDelta
            { index; delta = InputJsonSnapshot (Yojson.Safe.to_string input) })
     | Image { media_type; source }
     | Document { media_type; source }
     | Audio { media_type; source } ->
       (* Re-emit media payload through the typed media channel so a
          non-streamed media block survives an api_response -> synthetic SSE
          -> accumulator round-trip instead of collapsing to empty text. *)
       on_event
         (ContentBlockDelta
            { index; delta = MediaDelta { media_type; source } })
     | RedactedThinking _ | ToolReference _ | ToolResult _ -> ());
    on_event (ContentBlockStop { index })
  in
  let replay = Option.bind response.telemetry (fun telemetry -> telemetry.inline_content_replay) in
  (* [index] counts all wire blocks. [tool_ordinal] counts only tool calls,
     including unreadable calls that occupy a wire block of their own. *)
  let rec emit ~index ~tool_ordinal pending blocks rev_indices =
    match blocks with
    | [] ->
      List.iteri (fun offset call -> emit_unreadable (index + offset) call) pending;
      rev_indices
    | block :: rest ->
      let is_tool =
        match block with
        | ToolUse _ -> true
        | Text _ | Thinking _ | ReasoningDetails _ | RedactedThinking _ | ToolReference _
        | ToolResult _ | Image _ | Document _ | Audio _ -> false
      in
      (match pending with
       | call :: remaining when is_tool && call.tool_use_ordinal <= tool_ordinal ->
         emit_unreadable index call;
         emit ~index:(index + 1) ~tool_ordinal:(tool_ordinal + 1) remaining blocks rev_indices
       | [] | _ :: _ ->
         emit_content index block;
         let rev_indices = match replay with None -> [] | Some _ -> index :: rev_indices in
         let tool_ordinal = if is_tool then tool_ordinal + 1 else tool_ordinal in
         emit ~index:(index + 1) ~tool_ordinal pending rest rev_indices)
  in
  let rev_indices = emit ~index:0 ~tool_ordinal:0 unreadable response.content [] in
  (* Inline replay names positions in the canonical content. Unreadable calls
     can shift those positions in the stream. *)
  (match replay with
   | None -> ()
   | Some {Inline_content_replay.raw_content;block_indices} ->
     let stream_indices = Array.of_list (List.rev rev_indices) in
     let block_indices =
       List.map
         (fun position ->
            if position >= 0 && position < Array.length stream_indices
            then stream_indices.(position)
            else position)
         block_indices
     in
     on_event (InlineContentReplay {raw_content;block_indices}));
  on_event (MessageDelta { stop_reason = Some response.stop_reason; usage = None });
  on_event MessageStop
;;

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

[@@@coverage off]

(* parse_sse_event regression: the previous implementation returned [None]
   for both unknown event types and JSON parse failures, silently dropping
   the chunk. Downstream consumers then proceeded as if the chunk were a
   harmless heartbeat (like Ping), eventually finalizing without seeing
   MessageStop and presenting a phantom completion. The accumulator could
   not distinguish "no event in this chunk" from "we lost data here".
   These regression tests pin the new contract: the parser surfaces a
   structured failure event so the accumulator can react. *)

let%test "parse_sse_event: unknown event type yields SSEUnknownEventType" =
  let raw = "{\"type\":\"future_event_v3\"}" in
  match parse_sse_event None raw with
  | Some (SSEUnknownEventType { event_type; raw = r }) ->
    event_type = "future_event_v3" && r = raw
  | (Some (MessageStop | (InlineContentReplay _ | ResponsesOutputItems _ | Ping | (Connected | (MessageStart _ | (ContentBlockStart _ | (ContentBlockDelta _ | (ContentBlockStop _ | (MessageDelta _ | (SSEError _ | (NDJSONError _ | (SSEParseFailed _ | (NDJSONParseFailed _ | (SSEUnsupportedPart _ | (SSEUnsupportedResponse _ | (Timeout _ | (StreamIncomplete _ )))))))))))))))) | None) as unexpected_event -> let (_ : sse_event option) = unexpected_event in
    false
;;

let%test "parse_sse_event: malformed JSON yields SSEParseFailed" =
  let raw = "{not valid json" in
  match parse_sse_event None raw with
  | Some (SSEParseFailed { raw = r; reason }) -> r = raw && String.length reason > 0
  | (Some (MessageStop | (InlineContentReplay _ | ResponsesOutputItems _ | Ping | (Connected | (MessageStart _ | (ContentBlockStart _ | (ContentBlockDelta _ | (ContentBlockStop _ | (MessageDelta _ | (SSEError _ | (NDJSONError _ | (NDJSONParseFailed _ | (SSEUnknownEventType _ | (SSEUnsupportedPart _ | (SSEUnsupportedResponse _ | (Timeout _ | (StreamIncomplete _ )))))))))))))))) | None) as unexpected_event -> let (_ : sse_event option) = unexpected_event in
    false
;;

let%test "parse_sse_event: type field missing yields SSEParseFailed" =
  (* A valid JSON object without its discriminator is malformed protocol data,
     not a future event type. Preserve that distinction for the stream error
     classifier; do not manufacture an empty event type. *)
  let raw = "{\"id\":\"foo\"}" in
  match parse_sse_event None raw with
  | Some (SSEParseFailed { raw = observed_raw; reason }) ->
    observed_raw = raw && reason = "sse_event_type_missing"
  | (Some (MessageStop | (InlineContentReplay _ | ResponsesOutputItems _ | Ping | (Connected | (MessageStart _ | (ContentBlockStart _ | (ContentBlockDelta _ | (ContentBlockStop _ | (MessageDelta _ | (SSEError _ | (NDJSONError _ | (NDJSONParseFailed _ | (SSEUnknownEventType _ | (SSEUnsupportedPart _ | (SSEUnsupportedResponse _ | (Timeout _ | (StreamIncomplete _ )))))))))))))))) | None) as unexpected_event -> let (_ : sse_event option) = unexpected_event in
    false
;;

let%test "parse_sse_event: blank explicit event type yields SSEParseFailed" =
  let raw = "{}" in
  match parse_sse_event (Some "  ") raw with
  | Some (SSEParseFailed { raw = observed_raw; reason }) ->
    observed_raw = raw && reason = "sse_event_type_blank"
  | (Some (MessageStop | (InlineContentReplay _ | ResponsesOutputItems _ | Ping | (Connected | (MessageStart _ | (ContentBlockStart _ | (ContentBlockDelta _ | (ContentBlockStop _ | (MessageDelta _ | (SSEError _ | (NDJSONError _ | (NDJSONParseFailed _ | (SSEUnknownEventType _ | (SSEUnsupportedPart _ | (SSEUnsupportedResponse _ | (Timeout _ | (StreamIncomplete _ )))))))))))))))) | None) as unexpected_event -> let (_ : sse_event option) = unexpected_event in
    false
;;

let%test "parse_sse_event: non-string payload type yields SSEParseFailed" =
  let raw = "{\"type\":42}" in
  match parse_sse_event None raw with
  | Some (SSEParseFailed { raw = observed_raw; reason }) ->
    observed_raw = raw && reason = "sse_event_type_not_string"
  | (Some (MessageStop | (InlineContentReplay _ | ResponsesOutputItems _ | Ping | (Connected | (MessageStart _ | (ContentBlockStart _ | (ContentBlockDelta _ | (ContentBlockStop _ | (MessageDelta _ | (SSEError _ | (NDJSONError _ | (NDJSONParseFailed _ | (SSEUnknownEventType _ | (SSEUnsupportedPart _ | (SSEUnsupportedResponse _ | (Timeout _ | (StreamIncomplete _ )))))))))))))))) | None) as unexpected_event -> let (_ : sse_event option) = unexpected_event in
    false
;;

let%test "parse_sse_event: non-object payload yields SSEParseFailed" =
  let raw = "[]" in
  match parse_sse_event (Some "ping") raw with
  | Some (SSEParseFailed { raw = observed_raw; reason }) ->
    observed_raw = raw && reason = "sse_payload_must_be_object"
  | (Some (MessageStop | (InlineContentReplay _ | ResponsesOutputItems _ | Ping | (Connected | (MessageStart _ | (ContentBlockStart _ | (ContentBlockDelta _ | (ContentBlockStop _ | (MessageDelta _ | (SSEError _ | (NDJSONError _ | (NDJSONParseFailed _ | (SSEUnknownEventType _ | (SSEUnsupportedPart _ | (SSEUnsupportedResponse _ | (Timeout _ | (StreamIncomplete _ )))))))))))))))) | None) as unexpected_event -> let (_ : sse_event option) = unexpected_event in
    false
;;

let%test "parse_sse_event: known event still parses normally" =
  (* Sanity: refactor must not regress the happy path. *)
  let raw = "{\"type\":\"message_stop\"}" in
  match parse_sse_event None raw with
  | Some MessageStop -> true
  | (Some (InlineContentReplay _ | ResponsesOutputItems _ | Ping | (Connected | (MessageStart _ | (ContentBlockStart _ | (ContentBlockDelta _ | (ContentBlockStop _ | (MessageDelta _ | (SSEError _ | (NDJSONError _ | (SSEParseFailed _ | (NDJSONParseFailed _ | (SSEUnknownEventType _ | (SSEUnsupportedPart _ | (SSEUnsupportedResponse _ | (Timeout _ | (StreamIncomplete _ )))))))))))))))) | None) as unexpected_event -> let (_ : sse_event option) = unexpected_event in
    false
;;
