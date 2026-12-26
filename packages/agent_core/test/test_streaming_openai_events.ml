open Llm_provider.Types
open Test_streaming_openai_fixture

module S = Llm_provider.Streaming

module OW = Llm_provider.Openai_wire
module RD = Llm_provider.Reasoning_dialect
module Acc = Llm_provider.Complete_stream_acc

(* ── openai_chunk_to_events ─────────────────────────────── *)

let test_events_text_first_chunk () =
  let state = S.create_openai_stream_state () in
  let chunk : OW.openai_chunk =
    { chunk_id = "c"
    ; chunk_model = "m"
    ; delta_content = Some "Hi"
    ; delta_refusal = false
    ; delta_reasoning = None
    ; delta_reasoning_details = None
    ; delta_tool_calls = []
    ; delta_images = []
    ; finish_reason = None
    ; chunk_usage = None
    ; chunk_timings = None
    ; chunk_upstream_provider = None
    }
  in
  let events, _tel = S.openai_chunk_to_events state chunk in
  let events = expect_reported_start events in
  Alcotest.(check int) "2 events" 2 (List.length events);
  (match List.nth events 0 with
   | ContentBlockStart { index = 0; content_type; _ } ->
     Alcotest.(check string) "text type" "text" content_type
   | _ -> Alcotest.fail "expected ContentBlockStart");
  match List.nth events 1 with
  | ContentBlockDelta { index = 0; delta = TextDelta s } ->
    Alcotest.(check string) "text" "Hi" s
  | _ -> Alcotest.fail "expected TextDelta"
;;

let test_events_text_subsequent () =
  let state = S.create_openai_stream_state () in
  (* First chunk starts the block *)
  let _ =
    S.openai_chunk_to_events
      state
      { chunk_id = "c"
      ; chunk_model = "m"
      ; delta_content = Some "A"
      ; delta_refusal = false
      ; delta_reasoning = None
      ; delta_reasoning_details = None
      ; delta_tool_calls = []
      ; delta_images = []
      ; finish_reason = None
      ; chunk_usage = None
      ; chunk_timings = None
      ; chunk_upstream_provider = None
      }
  in
  (* Second chunk: no ContentBlockStart *)
  let events, _tel =
    S.openai_chunk_to_events
      state
      { chunk_id = "c"
      ; chunk_model = "m"
      ; delta_content = Some "B"
      ; delta_refusal = false
      ; delta_reasoning = None
      ; delta_reasoning_details = None
      ; delta_tool_calls = []
      ; delta_images = []
      ; finish_reason = None
      ; chunk_usage = None
      ; chunk_timings = None
      ; chunk_upstream_provider = None
      }
  in
  Alcotest.(check int) "1 event" 1 (List.length events);
  match List.hd events with
  | ContentBlockDelta { delta = TextDelta s; _ } -> Alcotest.(check string) "text" "B" s
  | _ -> Alcotest.fail "expected TextDelta only"
;;

let test_events_tool_call () =
  let state = S.create_openai_stream_state () in
  let tc : OW.openai_tool_call_delta =
    { tc_index = 0
    ; tc_id = Some "call_1"
    ; tc_name = Some "calc"
    ; tc_arguments = Some (OW.Args_fragment "{\"x\":1}")
    }
  in
  let events, _tel =
    S.openai_chunk_to_events
      state
      { chunk_id = "c"
      ; chunk_model = "m"
      ; delta_content = None
      ; delta_refusal = false
      ; delta_reasoning = None
      ; delta_reasoning_details = None
      ; delta_tool_calls = [ tc ]
      ; delta_images = []
      ; finish_reason = None
      ; chunk_usage = None
      ; chunk_timings = None
      ; chunk_upstream_provider = None
      }
  in
  let events = expect_reported_start events in
  Alcotest.(check int) "2 events" 2 (List.length events);
  (match List.nth events 0 with
   | ContentBlockStart { content_type; tool_id; tool_name; _ } ->
     Alcotest.(check string) "type" "tool_use" content_type;
     Alcotest.(check (option string)) "tool_id" (Some "call_1") tool_id;
     Alcotest.(check (option string)) "tool_name" (Some "calc") tool_name
   | _ -> Alcotest.fail "expected ContentBlockStart tool_use");
  match List.nth events 1 with
  | ContentBlockDelta { delta = InputJsonDelta s; _ } ->
    Alcotest.(check string) "args" {|{"x":1}|} s
  | _ -> Alcotest.fail "expected InputJsonDelta"
;;

let test_events_idless_tool_identity_matches_final_response () =
  let start_id, state, events = idless_openai_tool_start () in
  let acc = Acc.create_stream_acc () in
  List.iter (Acc.accumulate_event acc) events;
  let terminal, _ =
    S.openai_chunk_to_events
      state
      { chunk_id = "same-provider-chunk"
      ; chunk_model = "model"
      ; delta_content = None
      ; delta_refusal = false
      ; delta_reasoning = None
      ; delta_reasoning_details = None
      ; delta_tool_calls = []
      ; delta_images = []
      ; finish_reason = Some "tool_calls"
      ; chunk_usage = None
      ; chunk_timings = None
      ; chunk_upstream_provider = None
      }
  in
  List.iter (Acc.accumulate_event acc) terminal;
  let accounting, _ = S.openai_sse_parse_result_to_events state
      (OW.parse_openai_sse_chunk ~streaming_reasoning:RD.No_streaming_reasoning
        {|{"choices":[],"usage":{"prompt_tokens":7,"completion_tokens":3}}|}) in
  (match accounting with
   | [MessageDelta {stop_reason=None;usage=Some _}] -> ()
   | _ -> Alcotest.fail "metadata-poor accounting tail must remain usage only");
  List.iter (Acc.accumulate_event acc) accounting;
  match Acc.finalize_stream_acc acc with
  | Ok { id=response_id; model; content = [ ToolUse { id; name = "lookup"; _ } ]; usage=Some usage; _ } ->
    Alcotest.(check string) "start and final identity" start_id id;
    Alcotest.(check string) "tool-only response id" "same-provider-chunk" response_id;
    Alcotest.(check string) "tool-only reported model" "model" model;
    Alcotest.(check int) "usage tail input count" 7 usage.input_tokens;
    Alcotest.(check int) "usage tail output count" 3 usage.output_tokens
  | Ok _ -> Alcotest.fail "expected one finalized ToolUse"
  | Error _ -> Alcotest.fail "expected id-less normalized stream to finalize"
;;

let test_events_idless_tool_ids_are_unique_across_streams () =
  let first, _, _ = idless_openai_tool_start () in
  let second, _, _ = idless_openai_tool_start () in
  Alcotest.(check bool) "separate streams allocate distinct ids" true (first <> second)
;;

let test_events_parallel_idless_tool_ids_are_distinct () =
  let state = S.create_openai_stream_state () in
  let call tc_index =
    { OW.tc_index
    ; tc_id = None
    ; tc_name = Some "lookup"
    ; tc_arguments = Some (OW.Args_fragment {|{"q":"same"}|})
    }
  in
  let events, _ =
    S.openai_chunk_to_events
      state
      { chunk_id = "chunk"
      ; chunk_model = "model"
      ; delta_content = None
      ; delta_refusal = false
      ; delta_reasoning = None
      ; delta_reasoning_details = None
      ; delta_tool_calls = [ call 0; call 1 ]
      ; delta_images = []
      ; finish_reason = None
      ; chunk_usage = None
      ; chunk_timings = None
      ; chunk_upstream_provider = None
      }
  in
  let ids =
    List.filter_map
      (function
        | ContentBlockStart { content_type = "tool_use"; tool_id = Some id; _ } -> Some id
        | _ -> None)
      events
  in
  match ids with
  | [ first; second ] ->
    Alcotest.(check bool) "parallel identical calls stay distinct" true (first <> second)
  | _ -> Alcotest.fail "expected two identified tool starts"
;;

let test_events_late_provider_tool_id_fails_closed () =
  let _, state, _ = idless_openai_tool_start () in
  let events, _ =
    S.openai_chunk_to_events
      state
      { chunk_id = "same-provider-chunk"
      ; chunk_model = "model"
      ; delta_content = None
      ; delta_refusal = false
      ; delta_reasoning = None
      ; delta_reasoning_details = None
      ; delta_tool_calls =
          [ { OW.tc_index = 0
            ; tc_id = Some "provider-late-id"
            ; tc_name = None
            ; tc_arguments = Some (OW.Args_fragment "}")
            }
          ]
      ; delta_images = []
      ; finish_reason = None
      ; chunk_usage = None
      ; chunk_timings = None
      ; chunk_upstream_provider = None
      }
  in
  match events with
  | [ SSEParseFailed { reason; _ } ] ->
    Alcotest.(check string)
      "late provider identity is explicit"
      "late_provider_tool_call_id: provider identity arrived after an AGENT_CORE identity was \
       emitted"
      reason
  | _ -> Alcotest.fail "expected a typed late-provider-identity failure"
;;

let test_events_finish_reason () =
  let state = S.create_openai_stream_state () in
  let events, _tel =
    S.openai_chunk_to_events
      state
      { chunk_id = "c"
      ; chunk_model = "m"
      ; delta_content = None
      ; delta_refusal = false
      ; delta_tool_calls = []
      ; delta_reasoning = None
      ; delta_reasoning_details = None
      ; delta_images = []
      ; finish_reason = Some "stop"
      ; chunk_usage = None
      ; chunk_timings = None
      ; chunk_upstream_provider = None
      }
  in
  let events = expect_reported_start events in
  Alcotest.(check int) "1 event" 1 (List.length events);
  match List.hd events with
  | MessageDelta { stop_reason = Some EndTurn; _ } -> ()
  | _ -> Alcotest.fail "expected MessageDelta EndTurn"
;;

let test_events_tool_calls_finish () =
  let state = S.create_openai_stream_state () in
  let events, _tel =
    S.openai_chunk_to_events
      state
      { chunk_id = "c"
      ; chunk_model = "m"
      ; delta_content = None
      ; delta_refusal = false
      ; delta_tool_calls = []
      ; delta_reasoning = None
      ; delta_reasoning_details = None
      ; delta_images = []
      ; finish_reason = Some "tool_calls"
      ; chunk_usage = None
      ; chunk_timings = None
      ; chunk_upstream_provider = None
      }
  in
  let events = expect_reported_start events in
  match List.hd events with
  | MessageDelta { stop_reason = Some StopToolUse; _ } -> ()
  | _ -> Alcotest.fail "expected StopToolUse"
;;

let test_events_finish_closes_open_tool_block () =
  (* A tool block opened in an earlier chunk must receive a matching
     ContentBlockStop on the terminal finish chunk, so a per-message
     block-index consumer closes it before the next provider message reuses the
     same index. OpenAI-compat analogue of Anthropic's wire content_block_stop.
     Regression guard for the keeper-stream [tool_args_without_start]
     cross-message collision (deepseek-v4-flash via ollama_cloud). *)
  let state = S.create_openai_stream_state () in
  let tc : OW.openai_tool_call_delta =
    { tc_index = 0
    ; tc_id = Some "call_xq02glug"
    ; tc_name = Some "get_weather"
    ; tc_arguments = Some (OW.Args_fragment {|{"city":"Seoul"}|})
    }
  in
  let _open, _ =
    S.openai_chunk_to_events
      state
      { chunk_id = "c"
      ; chunk_model = "m"
      ; delta_content = None
      ; delta_refusal = false
      ; delta_reasoning = None
      ; delta_reasoning_details = None
      ; delta_tool_calls = [ tc ]
      ; delta_images = []
      ; finish_reason = None
      ; chunk_usage = None
      ; chunk_timings = None
      ; chunk_upstream_provider = None
      }
  in
  let events, _tel =
    S.openai_chunk_to_events
      state
      { chunk_id = "c"
      ; chunk_model = "m"
      ; delta_content = None
      ; delta_refusal = false
      ; delta_reasoning = None
      ; delta_reasoning_details = None
      ; delta_tool_calls = []
      ; delta_images = []
      ; finish_reason = Some "tool_calls"
      ; chunk_usage = None
      ; chunk_timings = None
      ; chunk_upstream_provider = None
      }
  in
  Alcotest.(check int) "stop + message_delta" 2 (List.length events);
  let stop_indices =
    List.filter_map
      (function
        | ContentBlockStop { index } -> Some index
        | _ -> None)
      events
  in
  Alcotest.(check (list int)) "open tool block 0 closed on finish" [ 0 ] stop_indices;
  match List.rev events with
  | MessageDelta { stop_reason = Some StopToolUse; _ } :: _ -> ()
  | _ -> Alcotest.fail "finish chunk must end with MessageDelta after closing blocks"
;;

let test_events_length_finish () =
  let state = S.create_openai_stream_state () in
  let events, _tel =
    S.openai_chunk_to_events
      state
      { chunk_id = "c"
      ; chunk_model = "m"
      ; delta_content = None
      ; delta_refusal = false
      ; delta_tool_calls = []
      ; delta_reasoning = None
      ; delta_reasoning_details = None
      ; delta_images = []
      ; finish_reason = Some "length"
      ; chunk_usage = None
      ; chunk_timings = None
      ; chunk_upstream_provider = None
      }
  in
  let events = expect_reported_start events in
  match List.hd events with
  | MessageDelta { stop_reason = Some MaxTokens; _ } -> ()
  | _ -> Alcotest.fail "expected MaxTokens"
;;

let test_events_empty_content_ignored () =
  let state = S.create_openai_stream_state () in
  let events, _tel =
    S.openai_chunk_to_events
      state
      { chunk_id = "c"
      ; chunk_model = "m"
      ; delta_content = Some ""
      ; delta_refusal = false
      ; delta_reasoning = None
      ; delta_reasoning_details = None
      ; delta_tool_calls = []
      ; delta_images = []
      ; finish_reason = None
      ; chunk_usage = None
      ; chunk_timings = None
      ; chunk_upstream_provider = None
      }
  in
  let events = expect_reported_start events in
  Alcotest.(check int) "0 events" 0 (List.length events)
;;

let test_events_reasoning_then_text () =
  let state = S.create_openai_stream_state () in
  let r_events, _tel =
    S.openai_chunk_to_events
      state
      { chunk_id = "c"
      ; chunk_model = "m"
      ; delta_content = None
      ; delta_refusal = false
      ; delta_reasoning = Some "thinking..."
      ; delta_reasoning_details = None
      ; delta_tool_calls = []
      ; delta_images = []
      ; finish_reason = None
      ; chunk_usage = None
      ; chunk_timings = None
      ; chunk_upstream_provider = None
      }
  in
  let r_events = expect_reported_start r_events in
  Alcotest.(check int) "2 events (start+delta)" 2 (List.length r_events);
  (match List.nth r_events 0 with
   | ContentBlockStart { index = 0; content_type; _ } ->
     Alcotest.(check string) "thinking type" "thinking" content_type
   | _ -> Alcotest.fail "expected ContentBlockStart thinking at index 0");
  (match List.nth r_events 1 with
   | ContentBlockDelta { index = 0; delta = ThinkingDelta s } ->
     Alcotest.(check string) "thinking text" "thinking..." s
   | _ -> Alcotest.fail "expected ThinkingDelta at index 0");
  let t_events, _tel =
    S.openai_chunk_to_events
      state
      { chunk_id = "c"
      ; chunk_model = "m"
      ; delta_content = Some "answer"
      ; delta_refusal = false
      ; delta_reasoning = None
      ; delta_reasoning_details = None
      ; delta_tool_calls = []
      ; delta_images = []
      ; finish_reason = None
      ; chunk_usage = None
      ; chunk_timings = None
      ; chunk_upstream_provider = None
      }
  in
  Alcotest.(check int) "2 events (start+delta)" 2 (List.length t_events);
  (match List.nth t_events 0 with
   | ContentBlockStart { index = 1; content_type; _ } ->
     Alcotest.(check string) "text type" "text" content_type
   | _ -> Alcotest.fail "expected ContentBlockStart text at index 1");
  match List.nth t_events 1 with
  | ContentBlockDelta { index = 1; delta = TextDelta s } ->
    Alcotest.(check string) "text" "answer" s
  | _ -> Alcotest.fail "expected TextDelta at index 1"
;;

(** Regression test for issue #332: thinking delta index must match
    the assigned block index across multiple streaming chunks. *)
let test_events_reasoning_delta_index_multi_chunk () =
  let state = S.create_openai_stream_state () in
  (* First reasoning chunk: starts block at index 0 *)
  let r1, _tel =
    S.openai_chunk_to_events
      state
      { chunk_id = "c"
      ; chunk_model = "m"
      ; delta_content = None
      ; delta_refusal = false
      ; delta_reasoning = Some "step 1"
      ; delta_reasoning_details = None
      ; delta_tool_calls = []
      ; delta_images = []
      ; finish_reason = None
      ; chunk_usage = None
      ; chunk_timings = None
      ; chunk_upstream_provider = None
      }
  in
  let r1 = expect_reported_start r1 in
  Alcotest.(check int) "2 events (start+delta)" 2 (List.length r1);
  (match List.nth r1 0 with
   | ContentBlockStart { index; content_type; _ } ->
     Alcotest.(check int) "thinking start index" 0 index;
     Alcotest.(check string) "thinking type" "thinking" content_type
   | _ -> Alcotest.fail "expected ContentBlockStart thinking");
  (match List.nth r1 1 with
   | ContentBlockDelta { index; delta = (ThinkingDelta _ | ThinkingSnapshot _) } ->
     Alcotest.(check int) "thinking delta index matches start" 0 index
   | _ -> Alcotest.fail "expected ThinkingDelta");
  (* Second reasoning chunk: must still use the same block index *)
  let r2, _tel =
    S.openai_chunk_to_events
      state
      { chunk_id = "c"
      ; chunk_model = "m"
      ; delta_content = None
      ; delta_refusal = false
      ; delta_reasoning = Some "step 2"
      ; delta_reasoning_details = None
      ; delta_tool_calls = []
      ; delta_images = []
      ; finish_reason = None
      ; chunk_usage = None
      ; chunk_timings = None
      ; chunk_upstream_provider = None
      }
  in
  Alcotest.(check int) "1 event (delta only)" 1 (List.length r2);
  (match List.hd r2 with
   | ContentBlockDelta { index; delta = ThinkingDelta s } ->
     Alcotest.(check int) "subsequent thinking delta index" 0 index;
     Alcotest.(check string) "text" "step 2" s
   | _ -> Alcotest.fail "expected ThinkingDelta at index 0");
  (* Text after thinking: must get index 1, not 0 *)
  let t_events, _tel =
    S.openai_chunk_to_events
      state
      { chunk_id = "c"
      ; chunk_model = "m"
      ; delta_content = Some "answer"
      ; delta_refusal = false
      ; delta_reasoning = None
      ; delta_reasoning_details = None
      ; delta_tool_calls = []
      ; delta_images = []
      ; finish_reason = None
      ; chunk_usage = None
      ; chunk_timings = None
      ; chunk_upstream_provider = None
      }
  in
  match List.nth t_events 1 with
  | ContentBlockDelta { index; delta = TextDelta _ } ->
    Alcotest.(check int) "text delta index" 1 index
  | _ -> Alcotest.fail "expected TextDelta at index 1"
;;

(** Regression test for issue #333: tool-first stream must assign correct
    text block index when text arrives after tool calls. *)
let test_events_tool_first_then_text () =
  let state = S.create_openai_stream_state () in
  (* Step 1: tool call arrives first, gets block index 0 *)
  let tc : OW.openai_tool_call_delta =
    { tc_index = 0
    ; tc_id = Some "call_1"
    ; tc_name = Some "get_weather"
    ; tc_arguments = Some (OW.Args_fragment {|{"city":"Seoul"}|})
    }
  in
  let tool_events, _tel =
    S.openai_chunk_to_events
      state
      { chunk_id = "c"
      ; chunk_model = "m"
      ; delta_content = None
      ; delta_refusal = false
      ; delta_reasoning = None
      ; delta_reasoning_details = None
      ; delta_tool_calls = [ tc ]
      ; delta_images = []
      ; finish_reason = None
      ; chunk_usage = None
      ; chunk_timings = None
      ; chunk_upstream_provider = None
      }
  in
  let tool_events = expect_reported_start tool_events in
  Alcotest.(check int) "2 tool events" 2 (List.length tool_events);
  (match List.nth tool_events 0 with
   | ContentBlockStart { index; content_type; _ } ->
     Alcotest.(check int) "tool start index" 0 index;
     Alcotest.(check string) "tool_use type" "tool_use" content_type
   | _ -> Alcotest.fail "expected ContentBlockStart tool_use");
  (match List.nth tool_events 1 with
   | ContentBlockDelta { index; delta = InputJsonDelta _; _ } ->
     Alcotest.(check int) "tool delta index" 0 index
   | _ -> Alcotest.fail "expected InputJsonDelta at index 0");
  (* Step 2: text arrives — must get index 1, not 0 *)
  let text_events, _tel =
    S.openai_chunk_to_events
      state
      { chunk_id = "c"
      ; chunk_model = "m"
      ; delta_content = Some "sunny"
      ; delta_refusal = false
      ; delta_reasoning = None
      ; delta_reasoning_details = None
      ; delta_tool_calls = []
      ; delta_images = []
      ; finish_reason = None
      ; chunk_usage = None
      ; chunk_timings = None
      ; chunk_upstream_provider = None
      }
  in
  Alcotest.(check int) "2 text events" 2 (List.length text_events);
  (match List.nth text_events 0 with
   | ContentBlockStart { index; content_type; _ } ->
     Alcotest.(check int) "text start index" 1 index;
     Alcotest.(check string) "text type" "text" content_type
   | _ -> Alcotest.fail "expected ContentBlockStart text at index 1");
  (match List.nth text_events 1 with
   | ContentBlockDelta { index; delta = TextDelta s } ->
     Alcotest.(check int) "text delta index" 1 index;
     Alcotest.(check string) "text content" "sunny" s
   | _ -> Alcotest.fail "expected TextDelta at index 1");
  (* Step 3: subsequent text must reuse the same block index *)
  let text2_events, _tel =
    S.openai_chunk_to_events
      state
      { chunk_id = "c"
      ; chunk_model = "m"
      ; delta_content = Some " today"
      ; delta_refusal = false
      ; delta_reasoning = None
      ; delta_reasoning_details = None
      ; delta_tool_calls = []
      ; delta_images = []
      ; finish_reason = None
      ; chunk_usage = None
      ; chunk_timings = None
      ; chunk_upstream_provider = None
      }
  in
  Alcotest.(check int) "1 event (delta only)" 1 (List.length text2_events);
  match List.hd text2_events with
  | ContentBlockDelta { index; delta = TextDelta s } ->
    Alcotest.(check int) "subsequent text index" 1 index;
    Alcotest.(check string) "subsequent text" " today" s
  | _ -> Alcotest.fail "expected TextDelta at index 1"
;;

(** Regression test for issue #333: multiple tool calls then text. *)
let test_events_multi_tool_then_text () =
  let state = S.create_openai_stream_state () in
  (* Two tool calls: indices 0 and 1 *)
  let tc0 : OW.openai_tool_call_delta =
    { tc_index = 0
    ; tc_id = Some "call_a"
    ; tc_name = Some "fn_a"
    ; tc_arguments = Some (OW.Args_fragment "{}")
    }
  in
  let tc1 : OW.openai_tool_call_delta =
    { tc_index = 1
    ; tc_id = Some "call_b"
    ; tc_name = Some "fn_b"
    ; tc_arguments = Some (OW.Args_fragment "{}")
    }
  in
  let _ =
    S.openai_chunk_to_events
      state
      { chunk_id = "c"
      ; chunk_model = "m"
      ; delta_content = None
      ; delta_refusal = false
      ; delta_reasoning = None
      ; delta_reasoning_details = None
      ; delta_tool_calls = [ tc0; tc1 ]
      ; delta_images = []
      ; finish_reason = None
      ; chunk_usage = None
      ; chunk_timings = None
      ; chunk_upstream_provider = None
      }
  in
  (* Text must get index 2 *)
  let text_events, _tel =
    S.openai_chunk_to_events
      state
      { chunk_id = "c"
      ; chunk_model = "m"
      ; delta_content = Some "result"
      ; delta_refusal = false
      ; delta_reasoning = None
      ; delta_reasoning_details = None
      ; delta_tool_calls = []
      ; delta_images = []
      ; finish_reason = None
      ; chunk_usage = None
      ; chunk_timings = None
      ; chunk_upstream_provider = None
      }
  in
  (match List.nth text_events 0 with
   | ContentBlockStart { index; _ } ->
     Alcotest.(check int) "text after 2 tools index" 2 index
   | _ -> Alcotest.fail "expected ContentBlockStart at index 2");
  match List.nth text_events 1 with
  | ContentBlockDelta { index; _ } ->
    Alcotest.(check int) "text delta after 2 tools index" 2 index
  | _ -> Alcotest.fail "expected ContentBlockDelta at index 2"
;;

(** Regression test for issue #333: tool between thinking and text. *)
let test_events_thinking_tool_text () =
  let state = S.create_openai_stream_state () in
  (* Thinking: gets index 0 *)
  let _ =
    S.openai_chunk_to_events
      state
      { chunk_id = "c"
      ; chunk_model = "m"
      ; delta_content = None
      ; delta_refusal = false
      ; delta_reasoning = Some "planning"
      ; delta_reasoning_details = None
      ; delta_tool_calls = []
      ; delta_images = []
      ; finish_reason = None
      ; chunk_usage = None
      ; chunk_timings = None
      ; chunk_upstream_provider = None
      }
  in
  (* Tool call: gets index 1 *)
  let tc : OW.openai_tool_call_delta =
    { tc_index = 0
    ; tc_id = Some "call_x"
    ; tc_name = Some "search"
    ; tc_arguments = Some (OW.Args_fragment "{}")
    }
  in
  let _ =
    S.openai_chunk_to_events
      state
      { chunk_id = "c"
      ; chunk_model = "m"
      ; delta_content = None
      ; delta_refusal = false
      ; delta_reasoning = None
      ; delta_reasoning_details = None
      ; delta_tool_calls = [ tc ]
      ; delta_images = []
      ; finish_reason = None
      ; chunk_usage = None
      ; chunk_timings = None
      ; chunk_upstream_provider = None
      }
  in
  (* Text: must get index 2 *)
  let text_events, _tel =
    S.openai_chunk_to_events
      state
      { chunk_id = "c"
      ; chunk_model = "m"
      ; delta_content = Some "found it"
      ; delta_refusal = false
      ; delta_reasoning = None
      ; delta_reasoning_details = None
      ; delta_tool_calls = []
      ; delta_images = []
      ; finish_reason = None
      ; chunk_usage = None
      ; chunk_timings = None
      ; chunk_upstream_provider = None
      }
  in
  (match List.nth text_events 0 with
   | ContentBlockStart { index; _ } ->
     Alcotest.(check int) "text after thinking+tool" 2 index
   | _ -> Alcotest.fail "expected ContentBlockStart at index 2");
  match List.nth text_events 1 with
  | ContentBlockDelta { index; delta = TextDelta s } ->
    Alcotest.(check int) "text delta index" 2 index;
    Alcotest.(check string) "text" "found it" s
  | _ -> Alcotest.fail "expected TextDelta at index 2"
;;

let test_events_reasoning_details_accumulates_typed () =
  let data =
    {|{"id":"c-minimax","model":"minimax-m3","choices":[{"index":0,"delta":{"reasoning_content":"inspect schema","reasoning_details":[{"type":"text","text":"inspect schema"}]},"finish_reason":null}]}|}
  in
  let chunk =
    match
      OW.parse_openai_sse_chunk ~streaming_reasoning:(RD.Delta_field_and_details "reasoning_content") data
    with
    | OW.Openai_chunk chunk -> chunk
    | OW.Openai_done | OW.Openai_empty | OW.Openai_provider_error _
    | OW.Openai_parse_failed _
  | OW.Openai_undeclared_reasoning_member _
      -> Alcotest.fail "expected OpenAI chunk"
  in
  let events, _tel = S.openai_chunk_to_events (S.create_openai_stream_state ()) chunk in
  (match events with
   | [ MessageStart {id="c-minimax";model="minimax-m3";usage=None}
     ; ContentBlockStart { index = 0; content_type = "reasoning_details"; _ }
     ; ContentBlockDelta
         { index = 0
         ; delta =
             ReasoningDetailsDelta
               { reasoning_content = Some "inspect schema"; details = [ detail ] }
         }
     ] ->
     Alcotest.(check (option string))
       "streamed detail text"
       (Some "inspect schema")
       detail.text
   | _ -> Alcotest.fail "expected reasoning_details start+delta");
  let acc = Acc.create_stream_acc () in
  List.iter (Acc.accumulate_event acc) events;
  Acc.accumulate_event acc (MessageDelta { stop_reason = Some EndTurn; usage = None });
  match Acc.finalize_stream_acc acc with
  | Ok { content = [ ReasoningDetails { reasoning_content; details } ]; _ } ->
    Alcotest.(check (option string))
      "final reasoning content"
      (Some "inspect schema")
      reasoning_content;
    (match details with
     | [ detail ] ->
       Alcotest.(check (option string))
         "final detail text"
         (Some "inspect schema")
         detail.text
     | _ -> Alcotest.fail "expected one final reasoning detail")
  | Ok _ -> Alcotest.fail "expected final ReasoningDetails block"
  | Error _ -> Alcotest.fail "expected successful accumulator finalization"
;;

(* ── tool-argument boundary (canonical accumulator) ─────────────────────────
   The canonical [Complete_stream_acc] finalize path must not coerce a
   malformed tool-argument buffer to empty arguments. A non-empty buffer that
   fails to parse never becomes a runnable [ToolUse]: the response carries it
   in [unreadable_tool_uses] with its text. An empty buffer is the legitimate
   no-arguments case and yields [`Assoc []]. (Agent Core contract S8: no
   silent permissive default.) *)
let test_stream_tool_args_malformed_is_not_runnable () =
  let module Acc = Llm_provider.Complete_stream_acc in
  let acc = Acc.create_stream_acc () in
  List.iter
    (Acc.accumulate_event acc)
    [ MessageStart { id = "m"; model = "m"; usage = None }
    ; ContentBlockStart
        { index = 0
        ; content_type = "tool_use"
        ; tool_id = Some "tu_bad"
        ; tool_name = Some "get_weather"
        }
    ; ContentBlockDelta { index = 0; delta = InputJsonDelta "not json{" }
    ; MessageDelta { stop_reason = Some StopToolUse; usage = None }
    ];
  match Acc.finalize_stream_acc acc with
  | Error _ -> Alcotest.fail "expected Ok: the response stands without the call"
  | Ok response ->
    Alcotest.(check int) "no runnable block" 0 (List.length response.content);
    (match response.unreadable_tool_uses with
     | [ { tool_use_id; arguments; _ } ] ->
       Alcotest.(check string) "call id" "tu_bad" tool_use_id;
       Alcotest.(check string) "argument text" "not json{" arguments
     | _ -> Alcotest.fail "expected one unreadable tool use")
;;

let test_stream_tool_args_empty_is_no_args () =
  let module Acc = Llm_provider.Complete_stream_acc in
  let acc = Acc.create_stream_acc () in
  List.iter
    (Acc.accumulate_event acc)
    [ MessageStart { id = "m"; model = "m"; usage = None }
    ; ContentBlockStart
        { index = 0
        ; content_type = "tool_use"
        ; tool_id = Some "tu_empty"
        ; tool_name = Some "now"
        }
      (* no InputJsonDelta: the argument buffer stays empty *)
    ; MessageDelta { stop_reason = Some StopToolUse; usage = None }
    ];
  match Acc.finalize_stream_acc acc with
  | Error _ ->
    Alcotest.fail "expected Ok: empty arguments are the legitimate no-args case"
  | Ok response ->
    (match response.content with
     | [ ToolUse { id; name; input } ] ->
       Alcotest.(check string) "tool id preserved" "tu_empty" id;
       Alcotest.(check string) "tool name preserved" "now" name;
       Alcotest.(check string)
         "empty args -> empty object"
         "{}"
         (Yojson.Safe.to_string input)
     | _ -> Alcotest.fail "expected a single ToolUse block")
;;

let test_stream_tool_args_valid_parsed () =
  let module Acc = Llm_provider.Complete_stream_acc in
  let acc = Acc.create_stream_acc () in
  List.iter
    (Acc.accumulate_event acc)
    [ MessageStart { id = "m"; model = "m"; usage = None }
    ; ContentBlockStart
        { index = 0
        ; content_type = "tool_use"
        ; tool_id = Some "tu_ok"
        ; tool_name = Some "get_weather"
        }
    ; ContentBlockDelta { index = 0; delta = InputJsonDelta "{\"city\":" }
    ; ContentBlockDelta { index = 0; delta = InputJsonDelta "\"Paris\"}" }
    ; MessageDelta { stop_reason = Some StopToolUse; usage = None }
    ];
  match Acc.finalize_stream_acc acc with
  | Error _ -> Alcotest.fail "expected Ok for valid tool arguments"
  | Ok response ->
    (match response.content with
     | [ ToolUse { input; _ } ] ->
       Alcotest.(check string)
         "parsed args preserved verbatim"
         {|{"city":"Paris"}|}
         (Yojson.Safe.to_string input)
     | _ -> Alcotest.fail "expected a single ToolUse block")
;;

let prelude_wire ?id ?model ?usage ?finish ?(delta=[]) () =
  `Assoc ((match id with None -> [] | Some id -> ["id",`String id])
    @ (match model with None -> [] | Some model -> ["model",`String model])
    @ (match usage with None -> [] | Some usage -> ["usage",usage])
    @ ["choices",`List [`Assoc (["delta",`Assoc delta]
        @ match finish with None -> [] | Some reason -> ["finish_reason",`String reason])]])
  |> Yojson.Safe.to_string
;;

let project_prelude_wire state wire =
  fst (S.openai_sse_parse_result_to_events state
    (OW.parse_openai_sse_chunk ~streaming_reasoning:RD.No_streaming_reasoning wire))
;;

let test_reported_prelude_uses_complete_pair_once () =
  let state = S.create_openai_stream_state ~model:"requested-alias" () in
  let empty = project_prelude_wire state {|{"choices":[]}|} in
  Alcotest.(check bool) "empty frame leaves the prelude window open" true (empty=[]);
  let partial_id = project_prelude_wire state (prelude_wire ~id:"partial-id" ()) in
  let partial_model = project_prelude_wire state (prelude_wire ~model:"partial-model" ()) in
  Alcotest.(check bool) "separate partial headers are not a reported pair" true
    (partial_id=[] && partial_model=[]);
  let first = project_prelude_wire state
      (prelude_wire ~id:"reported-id" ~model:"reported-model"
         ~delta:["content",`String "first"] ()) in
  ignore (expect_reported_start ~id:"reported-id" ~model:"reported-model" first);
  let repeated = project_prelude_wire state
      (prelude_wire ~id:"reported-id" ~model:"reported-model" ()) in
  Alcotest.(check bool) "repeated prelude adds no events" true (repeated=[]);
  let later = project_prelude_wire state
      (prelude_wire ~id:"different-id" ~model:"different-model"
         ~delta:["content",`String " second"] ~finish:"stop" ()) in
  Alcotest.(check bool) "later metadata is not another response boundary" false
    (List.exists (function MessageStart _ -> true | _ -> false) later);
  let acc = Acc.create_stream_acc () in
  List.iter (Acc.accumulate_event acc) (first @ repeated @ later);
  match Acc.finalize_stream_acc acc with
  | Ok response ->
      Alcotest.(check string) "first reported id retained" "reported-id" response.id;
      Alcotest.(check string) "reported model is not requested model" "reported-model" response.model;
      Alcotest.(check bool) "metadata changes do not reset content" true
        (response.content=[Text "first second"])
  | Error _ -> Alcotest.fail "reported metadata must not fail admitted output"
;;

let test_metadata_poor_output_never_gets_a_late_start () =
  let usage = `Assoc ["prompt_tokens",`Int 7;"completion_tokens",`Int 3] in
  let usage_only = Yojson.Safe.to_string (`Assoc ["choices",`List [];"usage",usage]) in
  let text_prefix ?id ?model () = prelude_wire ?id ?model ~usage
      ~delta:["content",`String "before"] () in
  List.iter (fun (first_wire,expected_text) ->
    let state = S.create_openai_stream_state ~model:"requested-alias" () in
    let first = project_prelude_wire state first_wire in
    let later = project_prelude_wire state
        (prelude_wire ~id:"late-id" ~model:"late-model"
           ~delta:["content",`String "after"] ~finish:"stop" ()) in
    Alcotest.(check bool) "no fabricated or late response start" false
      (List.exists (function MessageStart _ -> true | _ -> false) (first @ later));
    let acc = Acc.create_stream_acc () in
    List.iter (Acc.accumulate_event acc) (first @ later);
    match Acc.finalize_stream_acc acc with
    | Ok {content;usage=Some usage;id;model;_} ->
        Alcotest.(check string) "missing id stays unreported" "" id;
        Alcotest.(check string) "missing model stays unreported" "" model;
        Alcotest.(check bool) "content survives late complete metadata" true (content=[Text expected_text]);
        Alcotest.(check int) "earlier input usage survives" 7 usage.input_tokens;
        Alcotest.(check int) "earlier output usage survives" 3 usage.output_tokens
    | Ok _ -> Alcotest.fail "earlier usage was lost"
    | Error _ -> Alcotest.fail "metadata-poor admitted output must remain accepted")
    [text_prefix (),"beforeafter"; text_prefix ~id:"id-only" (),"beforeafter";
     text_prefix ~model:"model-only" (),"beforeafter";
     text_prefix ~id:"  " ~model:"\t" (),"beforeafter";
     usage_only,"after"]
;;

let test_reported_prelude_is_request_local () =
  List.iter (fun model ->
    let state = S.create_openai_stream_state () in
    let events = project_prelude_wire state
        (prelude_wire ~id:"reused-provider-id" ~model ()) in
    let remaining = expect_reported_start ~id:"reused-provider-id" ~model events in
    Alcotest.(check bool) "new request emits its own prelude without content" true (remaining=[]))
    ["first-model";"second-model"];
  let state = S.create_openai_stream_state () in
  let terminal = project_prelude_wire state "[DONE]" in
  Alcotest.(check bool) "sentinel remains a stop" true (terminal=[MessageStop]);
  let later = project_prelude_wire state
      (prelude_wire ~id:"late-id" ~model:"late-model" ()) in
  Alcotest.(check bool) "terminal sentinel closed the prelude window" true (later=[])
;;

(* mistral-large-4 streams the whole answer inside list-shaped
   delta.content: thinking fragments as thinking chunks (some with a
   "closed" marker, one without) and the visible text in the final chunk
   that also carries finish_reason stop -- no plain-string delta ever
   carries answer text. Recorded live 2026-11-06, reasoning_effort=low,
   api.mistral.ai (#49352); the trailing "p" members are the endpoint's
   prefix-cache hints and mean nothing to the parser. *)
let test_mistral_chunk_list_stream_finalizes () =
  let data_lines =
    [ {|{"id":"mistral-stream","object":"chat.completion.chunk","model":"mistral-large-4","choices":[{"index":0,"delta":{"role":"assistant","content":""},"finish_reason":null}]}|}
    ; {|{"id":"mistral-stream","object":"chat.completion.chunk","model":"mistral-large-4","choices":[{"index":0,"delta":{"content":""},"finish_reason":null}],"p":"abcdefghijkl"}|}
    ; {|{"id":"mistral-stream","object":"chat.completion.chunk","model":"mistral-large-4","choices":[{"index":0,"delta":{"content":[{"type":"thinking","thinking":[{"type":"text","text":"The user wants"}],"closed":true}]},"finish_reason":null}],"p":"abcd"}|}
    ; {|{"id":"mistral-stream","object":"chat.completion.chunk","model":"mistral-large-4","choices":[{"index":0,"delta":{"content":[{"type":"thinking","thinking":[{"type":"text","text":" me to reply with"}],"closed":true}]},"finish_reason":null}],"p":"abcdefghijklmn"}|}
    ; {|{"id":"mistral-stream","object":"chat.completion.chunk","model":"mistral-large-4","choices":[{"index":0,"delta":{"content":[{"type":"thinking","thinking":[{"type":"text","text":" the single word \""}],"closed":true}]},"finish_reason":null}],"p":"abcde"}|}
    ; {|{"id":"mistral-stream","object":"chat.completion.chunk","model":"mistral-large-4","choices":[{"index":0,"delta":{"content":[{"type":"thinking","thinking":[{"type":"text","text":"ok\". I should"}],"closed":true}]},"finish_reason":null}],"p":"abcdefghijkl"}|}
    ; {|{"id":"mistral-stream","object":"chat.completion.chunk","model":"mistral-large-4","choices":[{"index":0,"delta":{"content":[{"type":"thinking","thinking":[{"type":"text","text":" just"}]}]},"finish_reason":null}],"p":"abcdefghijklmnopqrstuvwxyz012345"}|}
    ; {|{"id":"mistral-stream","object":"chat.completion.chunk","model":"mistral-large-4","choices":[{"index":0,"delta":{"content":[{"type":"thinking","thinking":[{"type":"text","text":" output exactly that."}],"closed":true}]},"finish_reason":null}],"p":"a"}|}
    ; {|{"id":"mistral-stream","object":"chat.completion.chunk","model":"mistral-large-4","choices":[{"index":0,"delta":{"content":[{"type":"thinking","thinking":[]},{"type":"text","text":"ok"}]},"finish_reason":"stop"}],"usage":{"prompt_tokens":22,"total_tokens":46,"completion_tokens":24,"prompt_tokens_details":{"cached_tokens":0},"completion_tokens_details":{"reasoning_tokens":20},"service_tier":"standard"},"p":"abcdefghijklmnopqrstuvwxyz01234"}|}
    ]
  in
  let state = S.create_openai_stream_state ~provider:"mistral" ~model:"mistral-large-4" () in
  let acc = Acc.create_stream_acc () in
  List.iter
    (fun data ->
       match OW.parse_openai_sse_chunk ~streaming_reasoning:RD.No_streaming_reasoning data with
       | OW.Openai_chunk _ as parsed ->
         let events, _telemetry = S.openai_sse_parse_result_to_events state parsed in
         List.iter (Acc.accumulate_event acc) events
       | OW.Openai_empty -> ()
       | OW.Openai_done
       | OW.Openai_provider_error _
       | OW.Openai_parse_failed _
       | OW.Openai_undeclared_reasoning_member _ ->
         Alcotest.failf "captured stream must parse: %s" data)
    data_lines;
  (match Acc.finalize_stream_acc acc with
   | Ok { content; usage = Some usage; _ } ->
     (match content with
      | [ Thinking { signature; content = trace }; Text text ] ->
        Alcotest.(check bool) "thinking unsigned" true (signature = None);
        Alcotest.(check string)
          "thinking fragments concatenate in arrival order"
          "The user wants me to reply with the single word \"ok\". I should just output exactly that."
          trace;
        Alcotest.(check string) "visible answer from the last chunk" "ok" text;
        Alcotest.(check int) "usage input" 22 usage.input_tokens;
        Alcotest.(check int) "usage output counts the thinking tokens" 24 usage.output_tokens
      | _ ->
        Alcotest.failf
          "expected [Thinking; Text] from the chunk-list stream, got %d block(s)"
          (List.length content))
   | Ok _ -> Alcotest.fail "expected usage on the terminal chunk"
   | Error _ -> Alcotest.fail "captured chunk-list stream must finalize")
;;

let suites =
  let open Alcotest in
  [ ( "openai_chunk_to_events"
    , [ test_case "reported complete prelude once" `Quick test_reported_prelude_uses_complete_pair_once
      ; test_case "metadata-poor output preserves content and usage" `Quick test_metadata_poor_output_never_gets_a_late_start
      ; test_case "reported prelude is request local" `Quick test_reported_prelude_is_request_local
      ; test_case "text first chunk" `Quick test_events_text_first_chunk
      ; test_case "text subsequent" `Quick test_events_text_subsequent
      ; test_case "tool_call" `Quick test_events_tool_call
      ; test_case
            "id-less start identity equals finalized ToolUse"
            `Quick
            test_events_idless_tool_identity_matches_final_response
      ; test_case
            "id-less identities differ across streams"
            `Quick
            test_events_idless_tool_ids_are_unique_across_streams
      ; test_case
            "parallel id-less identities stay distinct"
            `Quick
            test_events_parallel_idless_tool_ids_are_distinct
      ; test_case
            "late provider identity fails closed"
            `Quick
            test_events_late_provider_tool_id_fails_closed
      ; test_case "finish stop" `Quick test_events_finish_reason
      ; test_case "finish tool_calls" `Quick test_events_tool_calls_finish
      ; test_case
            "finish closes open tool block"
            `Quick
            test_events_finish_closes_open_tool_block
      ; test_case "finish length" `Quick test_events_length_finish
      ; test_case "empty content ignored" `Quick test_events_empty_content_ignored
      ; test_case "reasoning then text" `Quick test_events_reasoning_then_text
      ; test_case
            "reasoning delta index multi-chunk (#332)"
            `Quick
            test_events_reasoning_delta_index_multi_chunk
      ; test_case "tool-first then text (#333)" `Quick test_events_tool_first_then_text
      ; test_case "multi-tool then text (#333)" `Quick test_events_multi_tool_then_text
      ; test_case "thinking + tool + text (#333)" `Quick test_events_thinking_tool_text
      ; test_case
            "reasoning details accumulates typed"
            `Quick
            test_events_reasoning_details_accumulates_typed
      ] )
  ; ( "tool_args_failclosed"
    , [ test_case
            "malformed args -> unreadable, not runnable"
            `Quick
            test_stream_tool_args_malformed_is_not_runnable
      ; test_case
            "empty args -> empty object (no-args)"
            `Quick
            test_stream_tool_args_empty_is_no_args
      ; test_case
            "valid args -> parsed verbatim"
            `Quick
            test_stream_tool_args_valid_parsed
      ] )
  ; ( "mistral_chunk_list_stream"
    , [ test_case
            "chunk-list stream finalizes thinking then answer"
            `Quick
            test_mistral_chunk_list_stream_finalizes
      ] )
  ]
