(* See openai_stream.mli for module rationale. *)

open Types
open Openai_wire
open Openai_stream_state

(** Project one parsed chunk into locally buffered events. Tool route failures
    remain typed so the caller can roll back tool-bearing chunks before any
    event escapes. *)
let project_openai_chunk ?tx (state : openai_stream_state) (chunk : openai_chunk)
  : (sse_event list * Telemetry_event.t option, sse_event) result
  =
  let events = ref [] in
  let emit evt = events := evt :: !events in
  let telemetry_event = ref None in
  state.refusal_seen <- state.refusal_seen || chunk.delta_refusal;
  (* Reasoning content delta — emitted before text *)
  let emit_thinking_delta text =
    (match state.thinking_state with
     | Not_thinking -> state.thinking_state <- Thinking_started (Unix.gettimeofday ())
     | Thinking_started _ | Thinking_done ->
       (* Already started, or model is re-emitting reasoning after a
          closure — keep current state. Enumerated explicitly so adding
          a new [thinking_state] variant forces review of how it should
          react to a fresh reasoning chunk. *)
       ());
    if not state.thinking_block_started
    then (
      state.thinking_block_index <- state.next_block_index;
      emit
        (ContentBlockStart
           { index = state.next_block_index
           ; content_type = "thinking"
           ; tool_id = None
           ; tool_name = None
           });
      state.thinking_block_started <- true;
      state.next_block_index <- state.next_block_index + 1);
    emit
      (ContentBlockDelta
         { index = state.thinking_block_index; delta = ThinkingDelta text })
  in
  (match chunk.delta_reasoning with
   | Some text when text <> "" -> emit_thinking_delta text
   | Some "" ->
     (match state.thinking_state with
      | Thinking_started t0 ->
        let thinking_duration_ms = (Unix.gettimeofday () -. t0) *. 1000.0 in
        state.thinking_state <- Thinking_done;
        telemetry_event
        := Some
             (Telemetry_event.Thinking_complete
                { provider = state.provider; model = state.model; thinking_duration_ms })
      | Not_thinking | Thinking_done ->
        (* Empty reasoning chunk while never started, or after a prior
           close — no telemetry to emit. Enumerated explicitly so a new
           [thinking_state] variant cannot silently inherit the no-op. *)
        ())
   | Some empty_reasoning ->
     let (_ : string) = empty_reasoning in
     ()
   | None -> ());
  (match chunk.delta_reasoning_details with
   | Some { delta_reasoning_content; delta_details } ->
     (match state.thinking_state with
      | Not_thinking -> state.thinking_state <- Thinking_started (Unix.gettimeofday ())
      | Thinking_started _ | Thinking_done -> ());
     let index = match state.reasoning_details_index with
       | Some index -> index
       | None ->
           let index = state.next_block_index in
           state.reasoning_details_index <- Some index;
           state.next_block_index <- index + 1;
           emit (ContentBlockStart {index; content_type = "reasoning_details";
                                    tool_id = None; tool_name = None});
           index
     in
     emit (ContentBlockDelta {index; delta = ReasoningDetailsDelta
       {reasoning_content=delta_reasoning_content;details=delta_details}})
   | None -> ());
  let emit_text_delta text =
    if not state.text_block_started
    then (
      state.text_block_index <- state.next_block_index;
      emit
        (ContentBlockStart
           { index = state.next_block_index
           ; content_type = "text"
           ; tool_id = None
           ; tool_name = None
           });
      state.text_block_started <- true;
      state.next_block_index <- state.next_block_index + 1);
    emit (ContentBlockDelta { index = state.text_block_index; delta = TextDelta text })
  in
  (* Explicit content framing is independent of the native reasoning dialect.
     Preserve inline segment order and distinct native/inline block identities. *)
  (match chunk.delta_content with
   | Some text when text <> "" ->
     (match state.inline_reasoning with
      | None -> emit_text_delta text
      | Some split ->
        if state.preserve_inline_content then state.inline_raw_rev <- text :: state.inline_raw_rev;
        emit_inline_segments state emit (Inline_reasoning_split.feed_segments split text))
   | Some empty_text ->
     if state.preserve_inline_content then state.inline_raw_rev <- empty_text :: state.inline_raw_rev
   | None -> ());
  (* OpenRouter/OpenAI-compatible image outputs carried on [delta.images] or
     image_url content parts emit a complete closed image block per image. *)
  List.iter
    (fun (media_type, source) ->
       let index = state.next_block_index in
       state.next_block_index <- index + 1;
       emit
         (ContentBlockStart
            { index; content_type = "image"; tool_id = None; tool_name = None });
       emit (ContentBlockDelta { index; delta = MediaDelta { media_type; source } });
       emit (ContentBlockStop { index }))
    chunk.delta_images;
  (* Tool call deltas are one state transaction with the rest of this chunk.
     A late identity/index conflict rolls back every earlier sibling and
     discards locally buffered events before the caller can observe them. *)
  let rec emit_tool_calls = function
    | [] -> Ok ()
    | (tc : openai_tool_call_delta) :: rest ->
      let resolution, start =
        resolve_tool_block
          ?tx
          state
          ~protocol:"openai"
          ~wire_index:tc.tc_index
          ~provider_tool_id:tc.tc_id
          ~tool_name:tc.tc_name
          ~index_policy:Next_available
          ~idless_semantics:Continue_by_wire_index
      in
      (match resolution with
       | Tool_block_rejected error -> Error error
       | Tool_block_resolved { block_index; _ } ->
         Option.iter emit start;
         (match tc.tc_arguments with
          | Some (Args_fragment args) when args <> "" ->
            emit (ContentBlockDelta { index = block_index; delta = InputJsonDelta args })
          | Some (Args_complete args) when args <> "" ->
            emit
              (ContentBlockDelta { index = block_index; delta = InputJsonSnapshot args })
          | Some (Args_fragment _ | Args_complete _) | None -> ());
         emit_tool_calls rest)
  in
  match emit_tool_calls chunk.delta_tool_calls with
  | Error error -> Error error
  | Ok () ->
    (* Finish reason -> MessageDelta *)
    (match chunk.finish_reason with
     | Some reason ->
       let stop_reason =
         (* OpenAI wire vocabulary -> PROVISIONAL stop_reason. The accumulated
            tool-block set is unknown at the chunk boundary (tool arguments arrive
            as deltas before this terminal chunk), so a "tool_calls" finish is
            recorded as a provisional StopToolUse and reconciled against the
            assembled content in Complete_stream_acc.finalize_stream_acc
            (Stop_reason_wire.reconcile). SSOT: the wire vocabulary lives in
            Stop_reason_wire, not in an unguarded chunk-level match. *)
         Stop_reason_wire.provisional_of_string reason
         |> Stop_reason_wire.with_refusal ~has_refusal:state.refusal_seen
       in
       (* Close every block this message opened before the terminal MessageDelta,
          mirroring Anthropic's content_block_stop-then-message_delta ordering.
          Without this the OpenAI-compat stream leaves tool blocks open and a
          downstream per-message block-index consumer collides on the next
          message's reused index. *)
       (* Bytes the inline-reasoning splitter was holding back belong to this
          message. Release them before the blocks close: an unterminated tag
          means the stream was cut mid-thought, and dropping what it carried
          would lose the reasoning outright. *)
       (match state.inline_reasoning with
        | None -> ()
        | Some split ->
          emit_inline_segments state emit (Inline_reasoning_split.flush_segments split));
       List.iter emit (openai_open_block_stops state);
       (match state.inline_reasoning with
        | None -> ()
        | Some _ when state.preserve_inline_content && state.inline_raw_rev <> [] -> emit (InlineContentReplay
            {raw_content=String.concat "" (List.rev state.inline_raw_rev);
             block_indices=List.rev state.inline_indices_rev})
        | Some _ -> ());
       emit
         (MessageDelta
            { stop_reason = Some stop_reason
            ; usage = chunk.chunk_usage
            })
     | None ->
       (* With stream_options.include_usage the provider sends token totals in a
          separate final chunk that has no finish_reason and an empty choices
          array (hence no content/tool deltas). Emit a MessageDelta carrying only
          the usage so the accumulator records it. The finish_reason branch above
          already forwards usage when a stop arrives in the same chunk, so the two
          paths are mutually exclusive and usage is never emitted twice. *)
       (match chunk.chunk_usage with
        | Some usage ->
          emit
            (MessageDelta
               { stop_reason = None
               ; usage = Some usage
               })
        | None -> ()));
    let events = List.rev !events in
    let events =
      match state.openai_prelude with
      | Reported_prelude_published | Output_without_prelude -> events
      | Awaiting_reported_metadata ->
        if not (Api_common.string_is_blank chunk.chunk_id)
           && not (Api_common.string_is_blank chunk.chunk_model)
        then (
          state.openai_prelude <- Reported_prelude_published;
          (* The pair belongs to this wire chunk. Never assemble it from
             separate partial headers or substitute the requested model.
             Usage remains on its existing MessageDelta, exactly once. *)
          MessageStart {id=chunk.chunk_id; model=chunk.chunk_model; usage=None} :: events)
        else (
          (* A late prelude is not a metadata update: accumulators and chat
             consumers treat it as a response boundary. Preserve the existing
             metadata-poor output rather than reopening it later. *)
          if events <> [] then state.openai_prelude <- Output_without_prelude;
          events)
    in
    Ok (events, !telemetry_event)
;;

(** Convert a parsed {!Openai_wire.openai_chunk} into {!sse_event} list.
    Synthesizes [ContentBlockStart] events on first occurrence of text content
    or each new tool-call identity, and matching stops on terminal chunks.

    Tool-bearing chunks are transactional: a sibling route conflict returns
    exactly one parse failure and rolls back every scalar/table mutation. The
    structurally exact no-tool fast path avoids transaction allocation for the
    common text/reasoning token stream. *)
let openai_chunk_to_events (state : openai_stream_state) (chunk : openai_chunk)
  : sse_event list * Telemetry_event.t option
  =
  match chunk.delta_tool_calls with
  | [] ->
    (match project_openai_chunk state chunk with
     | Ok result -> result
     | Error error -> [ error ], None)
  | _ :: _ ->
    let tx = begin_openai_projection state in
    (match project_openai_chunk ~tx state chunk with
     | Ok result -> result
     | Error error ->
       rollback_openai_projection tx;
       [ error ], None
     | exception exn ->
       rollback_openai_projection tx;
       raise exn)
;;

let openai_sse_parse_result_to_events state = function
  | Openai_chunk chunk -> openai_chunk_to_events state chunk
  | Openai_done ->
    (* The terminal sentinel is observable even without a preceding chunk.
       It closes the prelude window; later data must not invent a new start. *)
    (match state.openai_prelude with
     | Awaiting_reported_metadata -> state.openai_prelude <- Output_without_prelude
     | Reported_prelude_published | Output_without_prelude -> ());
    [ MessageStop ], None
  | Openai_empty -> [], None
  | Openai_provider_error { message; error_type; provider_status; report; raw } ->
    [ SSEError { message; error_type; provider_status; report; raw } ], None
  | Openai_parse_failed { reason; raw } -> [ SSEParseFailed { reason; raw } ], None
  | Openai_undeclared_reasoning_member { declared; member; raw } ->
    (* The stream fails on the chunk that exposed the row. The event keeps
       both members typed so the consumer can name the setting to correct;
       the raw payload is the evidence. *)
    [ SSEUndeclaredReasoningMember { declared; member; raw } ], None
;;
