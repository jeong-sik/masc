open Agent_core_test_deps
open Llm_provider
open Types
open Openai_wire
open Openai_stream_state
open Ollama_wire
open Ollama_stream

let test_thinking_text = function
  | ContentBlockDelta { delta = ThinkingDelta s | ThinkingSnapshot s; _ } -> Some s
  | ContentBlockDelta { delta = (TextDelta _ | (TextSnapshot _ | (ThinkingSignatureDelta _ | (RedactedThinkingSnapshot _ | (ReasoningDetailsDelta _ | (InputJsonDelta _ | (InputJsonSnapshot _ | MediaDelta _)))))));_}
  | MessageStop | InlineContentReplay _ | ResponsesOutputItems _ | PromptProgress _ | Ping | Connected | MessageStart _ | ContentBlockStart _ | ContentBlockStop _
  | MessageDelta _ | SSEError _ | NDJSONError _ | SSEParseFailed _ | SSEUndeclaredReasoningMember _ | NDJSONParseFailed _
  | SSEUnknownEventType _ | SSEUnsupportedPart _ | SSEUnsupportedResponse _ | Timeout _
  | StreamIncomplete _ -> None
;;

let test_reply_text = function
  | ContentBlockDelta { delta = TextDelta s; _ } -> Some s
  | ContentBlockDelta { delta = (TextSnapshot _ | ((ThinkingDelta _ | ThinkingSnapshot _) | (ThinkingSignatureDelta _ | (RedactedThinkingSnapshot _ | (ReasoningDetailsDelta _ | (InputJsonDelta _ | (InputJsonSnapshot _ | MediaDelta _)))))));_}
  | MessageStop | InlineContentReplay _ | ResponsesOutputItems _ | PromptProgress _ | Ping | Connected | MessageStart _ | ContentBlockStart _ | ContentBlockStop _
  | MessageDelta _ | SSEError _ | NDJSONError _ | SSEParseFailed _ | SSEUndeclaredReasoningMember _ | NDJSONParseFailed _
  | SSEUnknownEventType _ | SSEUnsupportedPart _ | SSEUnsupportedResponse _ | Timeout _
  | StreamIncomplete _ -> None
;;

let rules =
  [ holds "ollama_chunk_to_events: content delta emits Start+Delta" (fun () ->
      let state = create_openai_stream_state () in
      let chunk =
        { oll_model = "qwen3:8b"
        ; oll_delta_content = Some "hello"
        ; oll_delta_thinking = None
        ; oll_tool_calls = []
        ; oll_done_reason = None
        ; oll_is_done = false
        ; oll_usage = None
        ; oll_timings = None
        }
      in
      let events, _tel = ollama_chunk_to_events state chunk in
      match events with
      | [ ContentBlockStart { index = 0; content_type = "text"; _ }
        ; ContentBlockDelta { index = 0; delta = TextDelta "hello" }
        ] -> true
      | []
      | [ ( MessageStart _
          | ContentBlockStart _
          | ContentBlockDelta
              { delta =
                  ( TextDelta _
                  | TextSnapshot _
                  | (ThinkingDelta _ | ThinkingSnapshot _)
                  | ThinkingSignatureDelta _
                  | RedactedThinkingSnapshot _
                  | ReasoningDetailsDelta _
                  | InputJsonDelta _
                  | InputJsonSnapshot _
                  | MediaDelta _ )
              ; _
              }
          | ContentBlockStop _
          | MessageDelta
              { stop_reason =
                  ( None
                  | Some
                      ( EndTurn
                      | StopToolUse
                      | MaxTokens
                      | StopSequence
                      | Refusal
                      | ContentFilter
                      | RepetitionTruncation
                      | PauseTurn
                      | Compaction
                      | ContextWindowExceeded
                      | UnmatchedToolCalls
                      | Unknown _ ) )
              ; _
              }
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
          | StreamIncomplete _
           )
        ]
      | _ :: _ :: _ -> false)
  ; holds "ollama_chunk_to_events: subsequent content delta reuses block" (fun () ->
      let state = create_openai_stream_state () in
      let mk text =
        { oll_model = "qwen3:8b"
        ; oll_delta_content = Some text
        ; oll_delta_thinking = None
        ; oll_tool_calls = []
        ; oll_done_reason = None
        ; oll_is_done = false
        ; oll_usage = None
        ; oll_timings = None
        }
      in
      let _ = ollama_chunk_to_events state (mk "he") in
      let events, _tel = ollama_chunk_to_events state (mk "llo") in
      (* Second chunk: only Delta, no new Start *)
      match events with
      | [ ContentBlockDelta { index = 0; delta = TextDelta "llo" } ] -> true
      | []
      | [ ( MessageStart _
          | ContentBlockStart _
          | ContentBlockDelta
              { delta =
                  ( TextDelta _
                  | TextSnapshot _
                  | (ThinkingDelta _ | ThinkingSnapshot _)
                  | ThinkingSignatureDelta _
                  | RedactedThinkingSnapshot _
                  | ReasoningDetailsDelta _
                  | InputJsonDelta _
                  | InputJsonSnapshot _
                  | MediaDelta _ )
              ; _
              }
          | ContentBlockStop _
          | MessageDelta
              { stop_reason =
                  ( None
                  | Some
                      ( EndTurn
                      | StopToolUse
                      | MaxTokens
                      | StopSequence
                      | Refusal
                      | ContentFilter
                      | RepetitionTruncation
                      | PauseTurn
                      | Compaction
                      | ContextWindowExceeded
                      | UnmatchedToolCalls
                      | Unknown _ ) )
              ; _
              }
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
          | StreamIncomplete _
           )
        ]
      | _ :: _ :: _ -> false)
  ; holds "ollama_chunk_to_events: done with stop_reason emits MessageDelta" (fun () ->
      let state = create_openai_stream_state () in
      let chunk =
        { oll_model = "qwen3:8b"
        ; oll_delta_content = None
        ; oll_delta_thinking = None
        ; oll_tool_calls = []
        ; oll_done_reason = Some "stop"
        ; oll_is_done = true
        ; oll_usage =
            Some
              { input_tokens = 10
              ; output_tokens = 20
              ; cache_creation_input_tokens = 0
              ; cache_read_input_tokens = 0
              ; cost_usd = None
              }
        ; oll_timings = None
        }
      in
      let events, _tel = ollama_chunk_to_events state chunk in
      match events with
      | [ MessageDelta { stop_reason = Some EndTurn; usage = Some u }; MessageStop ] ->
        u.input_tokens = Some 10 && u.output_tokens = Some 20
      | []
      | [ ( MessageStart _
          | ContentBlockStart _
          | ContentBlockDelta
              { delta =
                  ( TextDelta _
                  | TextSnapshot _
                  | (ThinkingDelta _ | ThinkingSnapshot _)
                  | ThinkingSignatureDelta _
                  | RedactedThinkingSnapshot _
                  | ReasoningDetailsDelta _
                  | InputJsonDelta _
                  | InputJsonSnapshot _
                  | MediaDelta _ )
              ; _
              }
          | ContentBlockStop _
          | MessageDelta
              { stop_reason =
                  ( None
                  | Some
                      ( EndTurn
                      | StopToolUse
                      | MaxTokens
                      | StopSequence
                      | Refusal
                      | ContentFilter
                      | RepetitionTruncation
                      | PauseTurn
                      | Compaction
                      | ContextWindowExceeded
                      | UnmatchedToolCalls
                      | Unknown _ ) )
              ; _
              }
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
          | StreamIncomplete _
           )
        ]
      | _ :: _ :: _ -> false)
  ; holds "ollama_chunk_to_events: overflow reason stays typed" (fun () ->
      let state = create_openai_stream_state () in
      let chunk : ollama_chunk =
        { oll_model = "qwen3:8b"
        ; oll_delta_content = None
        ; oll_delta_thinking = None
        ; oll_tool_calls = []
        ; oll_done_reason = Some "model_context_window_exceeded"
        ; oll_is_done = true
        ; oll_usage = None
        ; oll_timings = None
        }
      in
      match fst (ollama_chunk_to_events state chunk) with
      | [ MessageDelta { stop_reason = Some ContextWindowExceeded; usage = None }
        ; MessageStop
        ] -> true
      | (MessageDelta { stop_reason = Some (ContextWindowExceeded); usage = None })::(MessageStop)::_::_
      | (MessageDelta { stop_reason = Some (ContextWindowExceeded); usage = None })::(InlineContentReplay _ | ResponsesOutputItems _ | PromptProgress _ | Ping | ( Connected | ( MessageStart _ | ( ContentBlockStart _ | ( ContentBlockDelta _ | ( ContentBlockStop _ | ( MessageDelta _ | ( SSEError _ | ( NDJSONError _ | ( SSEParseFailed _ | SSEUndeclaredReasoningMember _ | ( NDJSONParseFailed _ | ( SSEUnknownEventType _ | ( SSEUnsupportedPart _ | ( SSEUnsupportedResponse _ | ( Timeout _ | ( StreamIncomplete _ ))))))))))))))))::_
      | (MessageDelta { stop_reason = Some (ContextWindowExceeded); usage = None })::[]
      | (MessageDelta { stop_reason = Some (ContextWindowExceeded); usage = Some _ })::_
      | (MessageDelta { stop_reason = Some (EndTurn | (StopToolUse | (MaxTokens | (StopSequence | (Refusal | (ContentFilter | (RepetitionTruncation | (PauseTurn | (Compaction | (UnmatchedToolCalls | Unknown _)))))))))); usage = _ })::_
      | (MessageDelta { stop_reason = None; usage = _ })::_
      | (MessageStop | (InlineContentReplay _ | ResponsesOutputItems _ | PromptProgress _ | Ping | (Connected | (MessageStart _ | (ContentBlockStart _ | (ContentBlockDelta _ | (ContentBlockStop _ | (SSEError _ | (NDJSONError _ | (SSEParseFailed _ | SSEUndeclaredReasoningMember _ | (NDJSONParseFailed _ | (SSEUnknownEventType _ | (SSEUnsupportedPart _ | (SSEUnsupportedResponse _ | (Timeout _ | (StreamIncomplete _ ))))))))))))))))::_
      | [] -> false)
  ; holds "ollama_chunk_to_events: done without a usage report → usage=None" (fun () ->
      let state = create_openai_stream_state () in
      let chunk =
        { oll_model = "qwen3:8b"
        ; oll_delta_content = None
        ; oll_delta_thinking = None
        ; oll_tool_calls = []
        ; oll_done_reason = Some "stop"
        ; oll_is_done = true
        ; oll_usage = None
        ; oll_timings = None
        }
      in
      let events, _tel = ollama_chunk_to_events state chunk in
      match events with
      | [ MessageDelta { stop_reason = Some EndTurn; usage = None }; MessageStop ] -> true
      | ((MessageDelta { stop_reason = Some (EndTurn); usage = None })::(MessageStop)::_::_ | (MessageDelta { stop_reason = Some (EndTurn); usage = None })::(InlineContentReplay _ | ResponsesOutputItems _ | PromptProgress _ | Ping | (Connected | (MessageStart _ | (ContentBlockStart _ | (ContentBlockDelta _ | ( ContentBlockStop _ | ( MessageDelta _ | ( SSEError _ | ( NDJSONError _ | ( SSEParseFailed _ | SSEUndeclaredReasoningMember _ | ( NDJSONParseFailed _ | ( SSEUnknownEventType _ | ( SSEUnsupportedPart _ | ( SSEUnsupportedResponse _ | ( Timeout _ | ( StreamIncomplete _ ))))))))))))))))::_ | (MessageDelta { stop_reason = Some (EndTurn); usage = None })::[] | (MessageDelta { stop_reason = Some (EndTurn); usage = Some _ })::_ | (MessageDelta { stop_reason = Some (StopToolUse | (MaxTokens | (StopSequence | (Refusal | (ContentFilter | (RepetitionTruncation | (PauseTurn | (Compaction | (ContextWindowExceeded | (UnmatchedToolCalls | Unknown _)))))))))); usage = _ })::_ | (MessageDelta { stop_reason = None; usage = _ })::_ | (MessageStop | (InlineContentReplay _ | ResponsesOutputItems _ | PromptProgress _ | Ping | (Connected | (MessageStart _ | (ContentBlockStart _ | (ContentBlockDelta _ | (ContentBlockStop _ | (SSEError _ | (NDJSONError _ | (SSEParseFailed _ | SSEUndeclaredReasoningMember _ | (NDJSONParseFailed _ | (SSEUnknownEventType _ | (SSEUnsupportedPart _ | (SSEUnsupportedResponse _ | (Timeout _ | (StreamIncomplete _ ))))))))))))))))::_ | []) as unexpected_events -> let (_ : sse_event list) = unexpected_events in
        false)
  ; holds "ollama_chunk_to_events: tool_calls emit Start+InputJsonSnapshot" (fun () ->
      let state = create_openai_stream_state () in
      let chunk =
        { oll_model = "qwen3:8b"
        ; oll_delta_content = None
        ; oll_delta_thinking = None
        ; oll_tool_calls =
            [ { oll_tc_index = 0
              ; oll_tc_id = None
              ; oll_tc_name = Some "search"
              ; oll_tc_arguments = Some (Args_complete {|{"q":"hello"}|})
              }
            ]
        ; oll_done_reason = Some "tool_calls"
        ; oll_is_done = true
        ; oll_usage = None
        ; oll_timings = None
        }
      in
      let events, _tel = ollama_chunk_to_events state chunk in
      match events with
      | [ ContentBlockStart
            { index = 0
            ; content_type = "tool_use"
            ; tool_id = Some tool_id
            ; tool_name = Some "search"
            }
        ; ContentBlockDelta { index = 0; delta = InputJsonSnapshot args }
          (* The terminal chunk stops every open block, so the tool block's stop
             belongs between the arguments and the message end. *)
        ; ContentBlockStop { index = 0 }
        ; MessageDelta { stop_reason = Some StopToolUse; _ }
        ; MessageStop
        ] -> String.starts_with ~prefix:"call_agent_core_" tool_id && args = {|{"q":"hello"}|}
      | []
      | [ ( MessageStart _
          | ContentBlockStart _
          | ContentBlockDelta
              { delta =
                  ( TextDelta _
                  | TextSnapshot _
                  | (ThinkingDelta _ | ThinkingSnapshot _)
                  | ThinkingSignatureDelta _
                  | RedactedThinkingSnapshot _
                  | ReasoningDetailsDelta _
                  | InputJsonDelta _
                  | InputJsonSnapshot _
                  | MediaDelta _ )
              ; _
              }
          | ContentBlockStop _
          | MessageDelta
              { stop_reason =
                  ( None
                  | Some
                      ( EndTurn
                      | StopToolUse
                      | MaxTokens
                      | StopSequence
                      | Refusal
                      | ContentFilter
                      | RepetitionTruncation
                      | PauseTurn
                      | Compaction
                      | ContextWindowExceeded
                      | UnmatchedToolCalls
                      | Unknown _ ) )
              ; _
              }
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
          | StreamIncomplete _
           )
        ]
      | _ :: _ :: _ -> false)
  ; holds "ollama_chunk_to_events: thinking delta emits thinking block first" (fun () ->
      let state = create_openai_stream_state () in
      let chunk =
        { oll_model = "qwen3:8b"
        ; oll_delta_content = None
        ; oll_delta_thinking = Some "considering"
        ; oll_tool_calls = []
        ; oll_done_reason = None
        ; oll_is_done = false
        ; oll_usage = None
        ; oll_timings = None
        }
      in
      let events, _tel = ollama_chunk_to_events state chunk in
      match events with
      | [ ContentBlockStart { index = 0; content_type = "thinking"; _ }
        ; ContentBlockDelta { index = 0; delta = ThinkingDelta "considering" }
        ] -> true
      | []
      | [ ( MessageStart _
          | ContentBlockStart _
          | ContentBlockDelta
              { delta =
                  ( TextDelta _
                  | TextSnapshot _
                  | (ThinkingDelta _ | ThinkingSnapshot _)
                  | ThinkingSignatureDelta _
                  | RedactedThinkingSnapshot _
                  | ReasoningDetailsDelta _
                  | InputJsonDelta _
                  | InputJsonSnapshot _
                  | MediaDelta _ )
              ; _
              }
          | ContentBlockStop _
          | MessageDelta
              { stop_reason =
                  ( None
                  | Some
                      ( EndTurn
                      | StopToolUse
                      | MaxTokens
                      | StopSequence
                      | Refusal
                      | ContentFilter
                      | RepetitionTruncation
                      | PauseTurn
                      | Compaction
                      | ContextWindowExceeded
                      | UnmatchedToolCalls
                      | Unknown _ ) )
              ; _
              }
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
          | StreamIncomplete _
           )
        ]
      | _ :: _ :: _ -> false)
  ; holds "ollama_chunk_to_events: inline think tags split across chunks stay out of the \
          reply" (fun () ->
      (* An ollama-served template model that ignores think:false renders
         <think>...</think> inside [message.content]; a declared template model
         splits it here, tags fragmented across chunk boundaries included. *)
      let state = create_openai_stream_state ~inline_reasoning:true () in
      let feed content =
        let line =
          Printf.sprintf
            {|{"model":"qwen3:8b","message":{"role":"assistant","content":"%s"},"done":false}|}
            content
        in
        match parse_ollama_ndjson_chunk line with
        | Ollama_chunk chunk -> fst (ollama_chunk_to_events state chunk)
        | Ollama_provider_error _ | Ollama_parse_failed _ -> []
      in
      (* Bound in order: [@] does not fix the order its arguments are evaluated in,
         and a stream fed backwards proves nothing. *)
      let first = feed "<thi" in
      let second = feed "nk>mid</th" in
      let third = feed "ink>answer" in
      let events = first @ second @ third in
      List.filter_map test_thinking_text events = [ "mid" ]
      && List.filter_map test_reply_text events = [ "answer" ])
  ; holds "ollama_chunk_to_events: a cut thought is released as reasoning at done" (fun () ->
      let state = create_openai_stream_state ~inline_reasoning:true () in
      let feed line =
        match parse_ollama_ndjson_chunk line with
        | Ollama_chunk chunk -> fst (ollama_chunk_to_events state chunk)
        | Ollama_provider_error _ | Ollama_parse_failed _ -> []
      in
      let opened =
        feed
          {|{"model":"qwen3:8b","message":{"role":"assistant","content":"<think>cut off"},"done":false}|}
      in
      let terminal =
        feed
          {|{"model":"qwen3:8b","message":{"role":"assistant","content":""},"done":true,"done_reason":"stop"}|}
      in
      let events = opened @ terminal in
      List.filter_map test_thinking_text events = [ "cut off" ]
      && List.filter_map test_reply_text events = [])
  ; holds "ollama_chunk_to_events: text resuming after a think block stays well-formed" (fun () ->
      (* Each channel transition opens a fresh index, preserving the original
         order in both the live deltas and the final indexed block sequence. *)
      let state = create_openai_stream_state ~inline_reasoning:true () in
      let feed content =
        let line =
          Printf.sprintf
            {|{"model":"qwen3:8b","message":{"role":"assistant","content":"%s"},"done":false}|}
            content
        in
        match parse_ollama_ndjson_chunk line with
        | Ollama_chunk chunk -> fst (ollama_chunk_to_events state chunk)
        | Ollama_provider_error _ | Ollama_parse_failed _ -> []
      in
      let first = feed "answer " in
      let second = feed "<think>more</think>" in
      let third = feed " tail" in
      let events = first @ second @ third in
      let starts =
        List.filter_map
          (function
            | ContentBlockStart { index; content_type; _ } -> Some (index, content_type)
            | MessageStop | InlineContentReplay _ | ResponsesOutputItems _ | PromptProgress _ | Ping | Connected | MessageStart _ | ContentBlockDelta _ | ContentBlockStop _
            | MessageDelta _ | SSEError _ | NDJSONError _ | SSEParseFailed _ | SSEUndeclaredReasoningMember _ | NDJSONParseFailed _
            | SSEUnknownEventType _ | SSEUnsupportedPart _ | SSEUnsupportedResponse _ | Timeout _
            | StreamIncomplete _ -> None)
          events
      in
      List.filter_map test_thinking_text events = [ "more" ]
      && List.filter_map test_reply_text events = [ "answer "; " tail" ]
      && starts = [ 0, "text"; 1, "thinking"; 2, "text" ])
  ; holds "ollama_chunk_to_events: a refused chunk leaves nothing behind" (fun () ->
      let state = create_openai_stream_state () in
      let chunk text tool_calls =
        { oll_model = "qwen3:8b"
        ; oll_delta_content = Some text
        ; oll_delta_thinking = None
        ; oll_tool_calls = tool_calls
        ; oll_done_reason = None
        ; oll_is_done = false
        ; oll_usage = None
        ; oll_timings = None
        }
      in
      let call index =
        { oll_tc_index = index
        ; oll_tc_id = Some "call-a"
        ; oll_tc_name = Some "search"
        ; oll_tc_arguments = Some (Args_complete "{}")
        }
      in
      (* The second call names the first one's id at another index. *)
      let refused, _ =
        ollama_chunk_to_events state (chunk "discarded" [ call 0; call 1 ])
      in
      let next, _ = ollama_chunk_to_events state (chunk "kept" [ call 1 ]) in
      refused
      = [ SSEParseFailed
            { raw = "ollama tool_call index 1"
            ; reason =
                "provider_tool_call_id_route_conflict: one provider identity used multiple \
                 wire routes"
            }
        ]
      && next
         = [ ContentBlockStart
               { index = 0; content_type = "text"; tool_id = None; tool_name = None }
           ; ContentBlockDelta { index = 0; delta = TextDelta "kept" }
           ; ContentBlockStart
               { index = 1
               ; content_type = "tool_use"
               ; tool_id = Some "call-a"
               ; tool_name = Some "search"
               }
           ; ContentBlockDelta { index = 1; delta = InputJsonSnapshot "{}" }
           ])
  ]
;;

let suites = [ "ollama_stream", rules ]
