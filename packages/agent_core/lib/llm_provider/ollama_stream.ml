(* See ollama_stream.mli for module rationale. *)

open Types
open Openai_wire
open Openai_stream_state
open Ollama_wire

(** Convert a parsed {!Ollama_wire.ollama_chunk} into {!sse_event} list.
    Reuses {!openai_stream_state} for block index tracking. *)
let ollama_chunk_to_events (state : openai_stream_state) (chunk : ollama_chunk)
  : sse_event list * Telemetry_event.t option
  =
  let events = ref [] in
  let emit evt = events := evt :: !events in
  let telemetry_event = ref None in
  let emit_thinking_delta text =
    (match state.thinking_state with
     | Not_thinking -> state.thinking_state <- Thinking_started (Unix.gettimeofday ())
     | Thinking_started _ | Thinking_done -> ());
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
  (* Thinking content delta *)
  (match chunk.oll_delta_thinking with
   | Some text when text <> "" -> emit_thinking_delta text
   | Some empty_thinking ->
     let (_ : string) = empty_thinking in
     (match state.thinking_state with
      | Thinking_started t0 ->
        let thinking_duration_ms = (Unix.gettimeofday () -. t0) *. 1000.0 in
        state.thinking_state <- Thinking_done;
        telemetry_event
        := Some
             (Telemetry_event.Thinking_complete
                { provider = state.provider; model = state.model; thinking_duration_ms })
      | Not_thinking | Thinking_done -> ())
   | None ->
     (match state.thinking_state with
      | Thinking_started t0 ->
        let thinking_duration_ms = (Unix.gettimeofday () -. t0) *. 1000.0 in
        state.thinking_state <- Thinking_done;
        telemetry_event
        := Some
             (Telemetry_event.Thinking_complete
                { provider = state.provider; model = state.model; thinking_duration_ms })
      | Not_thinking | Thinking_done -> ()));
  (* Text content delta. A template-parser model puts reasoning in this
     channel wrapped in tags; split it the way the OpenAI-compatible
     projection does so the reply block carries the reply and nothing else. *)
  (match chunk.oll_delta_content with
   | Some text when text <> "" ->
     (match state.inline_reasoning with
      | None -> emit_text_delta text
      | Some split ->
        emit_inline_segments state emit (Inline_reasoning_split.feed_segments split text))
   | Some empty_text ->
     let (_ : string) = empty_text in
     ()
   | None -> ());
  (* Tool calls. Ollama native streams can emit complete calls in separate
     chunks; each chunk's JSON array restarts its positional index. Therefore
     an id-less [Args_complete] item is a new occurrence even when a prior
     chunk used the same array index. String argument fragments remain routed
     by wire index until their call completes. *)
  List.iter
    (fun (tc : ollama_tool_call_delta) ->
       let idless_semantics =
         match non_blank_provider_tool_id tc.oll_tc_id, tc.oll_tc_arguments with
         | Some _, (Some (Args_fragment _ | Args_complete _) | None) ->
           Continue_by_wire_index
         | None, Some (Args_complete _) -> Complete_occurrence
         | None, (Some (Args_fragment _) | None) -> Continue_by_wire_index
       in
       let block_idx =
         resolve_tool_block
           state
           ~protocol:"ollama"
           ~wire_index:tc.oll_tc_index
           ~provider_tool_id:tc.oll_tc_id
           ~tool_name:tc.oll_tc_name
           ~index_policy:Next_available
           ~idless_semantics
       in
       let resolution, start = block_idx in
       Option.iter emit start;
       match resolution, tc.oll_tc_arguments with
       | Tool_block_resolved { block_index; _ }, Some (Args_fragment args) when args <> ""
         -> emit (ContentBlockDelta { index = block_index; delta = InputJsonDelta args })
       | Tool_block_resolved { block_index; _ }, Some (Args_complete args) when args <> ""
         ->
         emit (ContentBlockDelta { index = block_index; delta = InputJsonSnapshot args })
       | Tool_block_resolved _, Some (Args_fragment _ | Args_complete _)
       | Tool_block_resolved _, None -> ()
       | Tool_block_rejected error, _ -> emit error)
    chunk.oll_tool_calls;
  (* Terminal chunk: emit MessageDelta with stop_reason + usage. *)
  if chunk.oll_is_done
  then (
    (* Bytes the inline-reasoning splitter was holding back belong to this
       message; an unterminated tag means the stream was cut mid-thought.
       Paths that never see a done chunk (provider error, truncated stream)
       retain an incomplete outcome. Previously emitted deltas are already
       observable; terminal validation cannot retract them. *)
    (match state.inline_reasoning with
     | None -> ()
     | Some split ->
       emit_inline_segments state emit (Inline_reasoning_split.flush_segments split));
    let stop_reason =
      match chunk.oll_done_reason with
      (* Non-streaming parsing can reject before returning content. Streaming
         may already have delivered deltas, so absence stays [None] and the
         accumulator returns typed [Stream_incomplete] at finalization. *)
      | None -> None
      | Some reason ->
        Some
          (Stop_reason_wire.of_finish
             (Stop_reason_wire.wire_finish_of_string reason)
             ~has_tool_blocks:
               (Hashtbl.length state.tool_block_indices > 0 || chunk.oll_tool_calls <> []))
    in
    List.iter emit (openai_open_block_stops state);
    let reported_cache_read =
      Option.bind chunk.oll_timings (fun t -> t.Types.cache_n)
    in
    emit
      (MessageDelta
         { stop_reason
         ; usage =
             Option.map
               (fun (u : Types.api_usage) : Types.delta_usage ->
                  { Types.empty_delta_usage with
                    input_tokens = Some u.input_tokens
                  ; output_tokens = Some u.output_tokens
                  ; cache_read_input_tokens = reported_cache_read
                  ; cost_usd = u.cost_usd
                  })
               chunk.oll_usage
         });
    emit MessageStop);
  List.rev !events, !telemetry_event
;;
