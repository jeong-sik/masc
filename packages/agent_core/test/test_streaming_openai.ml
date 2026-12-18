(** Unit tests for OpenAI-compatible SSE streaming parser. *)

open Llm_provider.Types
module S = Llm_provider.Streaming
module OL = Llm_provider.Ollama_wire
module OW = Llm_provider.Openai_wire
module RD = Llm_provider.Reasoning_dialect
module Acc = Llm_provider.Complete_stream_acc

let expect_reported_start ?(id="c") ?(model="m") = function
  | MessageStart {id=reported_id;model=reported_model;usage} :: events ->
      Alcotest.(check string) "reported response id" id reported_id;
      Alcotest.(check string) "reported response model" model reported_model;
      Alcotest.(check bool) "usage stays on its existing delta" true (Option.is_none usage);
      Alcotest.(check bool) "one response prelude" false
        (List.exists (function MessageStart _ -> true | _ -> false) events);
      events
  | _ -> Alcotest.fail "expected one reported response prelude before content"
;;

(* ── parse_openai_sse_chunk ─────────────────────────────── *)

let test_parse_text_chunk () =
  let data =
    {|{"id":"chatcmpl-abc","object":"chat.completion.chunk","model":"gpt-4","choices":[{"index":0,"delta":{"content":"Hello"},"finish_reason":null}]}|}
  in
  match OW.parse_openai_sse_chunk ~streaming_reasoning:RD.No_streaming_reasoning data with
  | OW.Openai_chunk chunk ->
    Alcotest.(check string) "id" "chatcmpl-abc" chunk.chunk_id;
    Alcotest.(check string) "model" "gpt-4" chunk.chunk_model;
    Alcotest.(check (option string)) "content" (Some "Hello") chunk.delta_content;
    Alcotest.(check (option string)) "finish" None chunk.finish_reason;
    Alcotest.(check int) "no tool_calls" 0 (List.length chunk.delta_tool_calls)
  | OW.Openai_done | OW.Openai_empty | OW.Openai_provider_error _
  | OW.Openai_parse_failed _
  | OW.Openai_undeclared_reasoning_member _
    -> Alcotest.fail "expected OpenAI chunk"
;;

let test_parse_done_sentinel () =
  match OW.parse_openai_sse_chunk ~streaming_reasoning:RD.No_streaming_reasoning "[DONE]" with
  | OW.Openai_done -> ()
  | OW.Openai_chunk _
  | OW.Openai_empty
  | OW.Openai_provider_error _
  | OW.Openai_parse_failed _
  | OW.Openai_undeclared_reasoning_member _ -> Alcotest.fail "expected Openai_done"
;;

let test_parse_finish_reason () =
  let data =
    {|{"id":"c-1","model":"m","choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}|}
  in
  match OW.parse_openai_sse_chunk ~streaming_reasoning:RD.No_streaming_reasoning data with
  | OW.Openai_chunk chunk ->
    Alcotest.(check (option string)) "finish" (Some "stop") chunk.finish_reason;
    Alcotest.(check (option string)) "no content" None chunk.delta_content;
    Alcotest.(check bool) "no timings" true (chunk.chunk_timings = None)
  | OW.Openai_done | OW.Openai_empty | OW.Openai_provider_error _
  | OW.Openai_parse_failed _
  | OW.Openai_undeclared_reasoning_member _
    -> Alcotest.fail "expected OpenAI chunk"
;;

(* Verbatim final chunk captured from llama-server b10180 (11b068d06) on
   2026-08-16: the [timings] object rides the finish_reason chunk without
   any opt-in, and [cache_n] is the KV-cache-reused prompt-token count. *)
let test_parse_final_chunk_llama_server_timings () =
  let data =
    {|{"choices":[{"finish_reason":"stop","index":0,"delta":{}}],"created":1786817415,"id":"chatcmpl-csKoSC2O1Q4NOnFgmxNXcgXu8YZWWITo","model":"qwen3.8-27b","system_fingerprint":"b10180-11b068d06","object":"chat.completion.chunk","timings":{"cache_n":0,"prompt_n":14,"prompt_ms":572.696,"prompt_per_token_ms":40.90685714285714,"prompt_per_second":24.445779261597774,"predicted_n":2,"predicted_ms":122.729,"predicted_per_token_ms":61.3645,"predicted_per_second":16.296066944243005}}|}
  in
  match OW.parse_openai_sse_chunk ~streaming_reasoning:RD.No_streaming_reasoning data with
  | OW.Openai_chunk chunk ->
    Alcotest.(check (option string)) "finish" (Some "stop") chunk.finish_reason;
    (match chunk.chunk_timings with
     | None -> Alcotest.fail "expected chunk_timings"
     | Some t ->
       Alcotest.(check (option int)) "cache_n" (Some 0) t.cache_n;
       Alcotest.(check (option int)) "prompt_n" (Some 14) t.prompt_n;
       Alcotest.(check (option int)) "predicted_n" (Some 2) t.predicted_n;
       (match t.prompt_ms with
        | Some ms -> Alcotest.(check bool) "prompt_ms" true (abs_float (ms -. 572.696) < 0.001)
        | None -> Alcotest.fail "expected prompt_ms"))
  | OW.Openai_done | OW.Openai_empty | OW.Openai_provider_error _
  | OW.Openai_parse_failed _
  | OW.Openai_undeclared_reasoning_member _
    -> Alcotest.fail "expected OpenAI chunk"
;;

(* Verbatim prompt_progress chunk shape from llama-server b10180 (matches
   upstream server-task.cpp to_json_oaicompat_chat is_progress branch): a
   choice whose delta carries only role with content:null, no finish_reason,
   and the progress payload on an unknown top-level key. The parser must
   preserve its reported response metadata as a prelude without fabricating
   content or polluting first-token metrics. *)
let test_parse_prompt_progress_chunk_reports_prelude () =
  let data =
    {|{"choices":[{"finish_reason":null,"index":0,"delta":{"role":"assistant","content":null}}],"created":1786821448,"id":"chatcmpl-Fdm6BTycfa2vhBZkSBkKeuDjyviIE2Ve","model":"qwen3.8-27b","system_fingerprint":"b10180-11b068d06","object":"chat.completion.chunk","prompt_progress":{"total":15,"cache":0,"processed":11,"time_ms":7}}|}
  in
  let parsed =
    OW.parse_openai_sse_chunk ~streaming_reasoning:RD.No_streaming_reasoning data
  in
  (match parsed with
   | OW.Openai_chunk chunk ->
     Alcotest.(check (option string)) "no content delta" None chunk.delta_content;
     Alcotest.(check (option string)) "no reasoning delta" None chunk.delta_reasoning;
     Alcotest.(check int) "no tool_calls" 0 (List.length chunk.delta_tool_calls);
     Alcotest.(check (option string)) "no finish" None chunk.finish_reason;
     Alcotest.(check bool) "no timings" true (chunk.chunk_timings = None)
   | OW.Openai_done | OW.Openai_empty | OW.Openai_provider_error _
   | OW.Openai_parse_failed _
  | OW.Openai_undeclared_reasoning_member _
     -> Alcotest.fail "expected OpenAI chunk");
  let state = S.create_openai_stream_state ~provider:"openai" ~model:"m" () in
  let events, _telemetry = S.openai_sse_parse_result_to_events state parsed in
  Alcotest.(check bool) "a metadata prelude is not a first token" false
    (List.exists S.sse_event_is_first_token_signal events);
  let content_events = expect_reported_start
      ~id:"chatcmpl-Fdm6BTycfa2vhBZkSBkKeuDjyviIE2Ve" ~model:"qwen3.8-27b" events in
  Alcotest.(check int) "no content events" 0 (List.length content_events)
;;

let test_parse_final_chunk_timings_cache_hit () =
  let data =
    {|{"choices":[{"finish_reason":"stop","index":0,"delta":{}}],"id":"c-9","model":"qwen3.8-27b","object":"chat.completion.chunk","timings":{"cache_n":1741,"prompt_n":26,"prompt_ms":709.5,"predicted_n":512,"predicted_ms":54893.4,"predicted_per_second":9.3}}|}
  in
  match OW.parse_openai_sse_chunk ~streaming_reasoning:RD.No_streaming_reasoning data with
  | OW.Openai_chunk { chunk_timings = Some t; _ } ->
    Alcotest.(check (option int)) "cache_n" (Some 1741) t.cache_n;
    Alcotest.(check (option int)) "prompt_n" (Some 26) t.prompt_n
  | OW.Openai_chunk { chunk_timings = None; _ } -> Alcotest.fail "expected timings"
  | OW.Openai_done | OW.Openai_empty | OW.Openai_provider_error _
  | OW.Openai_parse_failed _
  | OW.Openai_undeclared_reasoning_member _
    -> Alcotest.fail "expected OpenAI chunk"
;;

let test_parse_sse_chunk_cache_write_reasoning_and_upstream_provider () =
  let data =
    {|{"id":"gen-or-sse-1","provider":"Anthropic","model":"anthropic/claude-opus-5","choices":[],"usage":{"prompt_tokens":1500,"completion_tokens":320,"prompt_tokens_details":{"cached_tokens":900,"cache_write_tokens":450},"completion_tokens_details":{"reasoning_tokens":140},"cost":0.0125}}|}
  in
  (match OW.parse_openai_sse_chunk ~streaming_reasoning:RD.No_streaming_reasoning data with
   | OW.Openai_chunk chunk ->
     Alcotest.(check (option string))
       "sse upstream_provider"
       (Some "Anthropic")
       chunk.chunk_upstream_provider;
     (match chunk.chunk_usage with
      | Some u ->
        Alcotest.(check (option int)) "sse input" (Some 1500) u.input_tokens;
        Alcotest.(check (option int)) "sse output" (Some 320) u.output_tokens;
        Alcotest.(check (option int)) "sse cache_read" (Some 900) u.cache_read_input_tokens;
        Alcotest.(check (option int))
          "sse cache_write"
          (Some 450)
          u.cache_creation_input_tokens;
        Alcotest.(check (option int)) "sse reasoning_tokens" (Some 140) u.reasoning_tokens
      | None -> Alcotest.fail "expected chunk_usage")
   | OW.Openai_done | OW.Openai_empty | OW.Openai_provider_error _
   | OW.Openai_parse_failed _
   | OW.Openai_undeclared_reasoning_member _ -> Alcotest.fail "expected OpenAI chunk");
  let plain =
    {|{"id":"chatcmpl-plain","provider":"  ","model":"gpt-5.5","choices":[{"index":0,"delta":{"content":"hi"},"finish_reason":null}]}|}
  in
  match OW.parse_openai_sse_chunk ~streaming_reasoning:RD.No_streaming_reasoning plain with
  | OW.Openai_chunk chunk ->
    Alcotest.(check (option string))
      "blank upstream_provider is None"
      None
      chunk.chunk_upstream_provider
  | OW.Openai_done | OW.Openai_empty | OW.Openai_provider_error _
  | OW.Openai_parse_failed _
  | OW.Openai_undeclared_reasoning_member _ -> Alcotest.fail "expected OpenAI chunk"
;;

let test_parse_tool_call_start () =
  let data =
    {|{"id":"c-2","model":"m","choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"id":"call_abc","type":"function","function":{"name":"get_weather","arguments":""}}]},"finish_reason":null}]}|}
  in
  match OW.parse_openai_sse_chunk ~streaming_reasoning:RD.No_streaming_reasoning data with
  | OW.Openai_chunk chunk ->
    Alcotest.(check int) "1 tool_call" 1 (List.length chunk.delta_tool_calls);
    let tc = List.hd chunk.delta_tool_calls in
    Alcotest.(check int) "tc_index" 0 tc.tc_index;
    Alcotest.(check (option string)) "tc_id" (Some "call_abc") tc.tc_id;
    Alcotest.(check (option string)) "tc_name" (Some "get_weather") tc.tc_name;
    (match tc.tc_arguments with
     | Some (OW.Args_fragment s) -> Alcotest.(check string) "tc_args" "" s
     | _ -> Alcotest.fail "expected Args_fragment for empty string arguments")
  | OW.Openai_done | OW.Openai_empty | OW.Openai_provider_error _
  | OW.Openai_parse_failed _
  | OW.Openai_undeclared_reasoning_member _
    -> Alcotest.fail "expected OpenAI chunk"
;;

let test_parse_tool_call_args () =
  let data =
    {|{"id":"c-3","model":"m","choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"function":{"arguments":"{\"loc"}}]},"finish_reason":null}]}|}
  in
  match OW.parse_openai_sse_chunk ~streaming_reasoning:RD.No_streaming_reasoning data with
  | OW.Openai_chunk chunk ->
    let tc = List.hd chunk.delta_tool_calls in
    (match tc.tc_arguments with
     | Some (OW.Args_fragment s) -> Alcotest.(check string) "args" {|{"loc|} s
     | _ -> Alcotest.fail "expected Args_fragment for string arguments");
    Alcotest.(check (option string)) "no id" None tc.tc_id;
    Alcotest.(check (option string)) "no name" None tc.tc_name
  | OW.Openai_done | OW.Openai_empty | OW.Openai_provider_error _
  | OW.Openai_parse_failed _
  | OW.Openai_undeclared_reasoning_member _
    -> Alcotest.fail "expected OpenAI chunk"
;;

let test_parse_usage () =
  let data =
    {|{"id":"c-4","model":"m","choices":[{"index":0,"delta":{},"finish_reason":"stop"}],"usage":{"prompt_tokens":10,"completion_tokens":5,"total_tokens":15}}|}
  in
  match OW.parse_openai_sse_chunk ~streaming_reasoning:RD.No_streaming_reasoning data with
  | OW.Openai_chunk chunk ->
    (match chunk.chunk_usage with
     | Some u ->
       Alcotest.(check (option int)) "input" (Some 10) u.input_tokens;
       Alcotest.(check (option int)) "output" (Some 5) u.output_tokens
     | None -> Alcotest.fail "expected usage")
  | OW.Openai_done | OW.Openai_empty | OW.Openai_provider_error _
  | OW.Openai_parse_failed _
  | OW.Openai_undeclared_reasoning_member _
    -> Alcotest.fail "expected OpenAI chunk"
;;

let test_parse_invalid_json () =
  match OW.parse_openai_sse_chunk ~streaming_reasoning:RD.No_streaming_reasoning "not json" with
  | OW.Openai_parse_failed { raw; reason } ->
    Alcotest.(check string) "raw invalid JSON" "not json" raw;
    Alcotest.(check bool) "typed JSON failure reason" true (String.length reason > 0)
  | OW.Openai_chunk _
  | OW.Openai_done
  | OW.Openai_empty
  | OW.Openai_provider_error _
  | OW.Openai_undeclared_reasoning_member _ ->
    Alcotest.fail "expected Openai_parse_failed"
;;

let test_parse_empty_choices () =
  let data = {|{"id":"c-5","model":"m","choices":[]}|} in
  match OW.parse_openai_sse_chunk ~streaming_reasoning:RD.No_streaming_reasoning data with
  | OW.Openai_empty -> ()
  | OW.Openai_chunk _
  | OW.Openai_done
  | OW.Openai_provider_error _
  | OW.Openai_parse_failed _
  | OW.Openai_undeclared_reasoning_member _ -> Alcotest.fail "expected Openai_empty"
;;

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

let idless_openai_tool_start () =
  let state = S.create_openai_stream_state () in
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
            ; tc_id = None
            ; tc_name = Some "lookup"
            ; tc_arguments = Some (OW.Args_fragment {|{"q":"same"}|})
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
  | [ MessageStart {id="same-provider-chunk";model="model";usage=None}
    ; ContentBlockStart { index = 0; content_type = "tool_use"; tool_id = Some id; _ }
    ; ContentBlockDelta { index = 0; delta = InputJsonDelta _ }
    ] -> id, state, events
  | _ -> Alcotest.fail "expected id-less call to receive one identity at block start"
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

let gateway_spend_testable = Alcotest.testable pp_reported_gateway_spend ( = )

(* What the OpenCode Go gateway returned for one real streaming request. *)
let gateway_usage_json =
  {|"usage":{"prompt_tokens":37,"completion_tokens":16,"cost":0,"opencode":{"billing_source":"go-plus","list_cost":3.03e-05,"allowance":3.636e-05}}|}

let expected_gateway_spend : reported_gateway_spend =
  { billing_source = Some "go-plus"
  ; list_cost_usd = Some 3.03e-05
  ; allowance_usd = Some 3.636e-05
  }

(* The gateway puts the spend in the stop chunk or in a trailing chunk with no
   choices; the parser must keep it from either. *)
let test_parse_gateway_spend_in_both_chunk_shapes () =
  let check_shape label data =
    match OW.parse_openai_sse_chunk ~streaming_reasoning:RD.No_streaming_reasoning data with
    | OW.Openai_chunk chunk ->
      (match chunk.chunk_usage with
       | Some u ->
         Alcotest.(check (option gateway_spend_testable))
           label (Some expected_gateway_spend) u.gateway_spend
       | None -> Alcotest.fail (label ^ ": expected usage"))
    | OW.Openai_done | OW.Openai_empty | OW.Openai_provider_error _
    | OW.Openai_parse_failed _
    | OW.Openai_undeclared_reasoning_member _
      -> Alcotest.fail (label ^ ": expected OpenAI chunk")
  in
  check_shape "stop chunk"
    ({|{"id":"c-gw","model":"m","choices":[{"index":0,"delta":{},"finish_reason":"stop"}],|}
     ^ gateway_usage_json ^ "}");
  check_shape "trailing usage chunk"
    ({|{"id":"c-gw","model":"m","choices":[],|} ^ gateway_usage_json ^ "}")
;;

let test_gateway_spend_reaches_stream_telemetry () =
  let _, state, events = idless_openai_tool_start () in
  let acc = Acc.create_stream_acc () in
  List.iter (Acc.accumulate_event acc) events;
  let terminal, _ =
    S.openai_chunk_to_events
      state
      { chunk_id = "gateway-chunk"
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
  let accounting, _ =
    S.openai_sse_parse_result_to_events state
      (OW.parse_openai_sse_chunk ~streaming_reasoning:RD.No_streaming_reasoning
         ({|{"choices":[],|} ^ gateway_usage_json ^ "}"))
  in
  List.iter (Acc.accumulate_event acc) accounting;
  match Acc.finalize_stream_acc acc with
  | Ok { telemetry = Some tel; _ } ->
    Alcotest.(check (option gateway_spend_testable))
      "the finished response's telemetry carries the gateway spend"
      (Some expected_gateway_spend) tel.reported_gateway_spend
  | Ok { telemetry = None; _ } -> Alcotest.fail "expected telemetry on the stream response"
  | Error _ -> Alcotest.fail "expected the stream to finalize"
;;

let empty_delta_usage : delta_usage =
  { input_tokens = None
  ; output_tokens = None
  ; cache_creation_input_tokens = None
  ; cache_read_input_tokens = None
  ; cost_usd = None
  ; reasoning_tokens = None
  ; cache_write_lifetime = None
  ; cache_write_breakdown = None
  ; gateway_spend = None
  }

(* A delta that carries only the gateway spend must not be dropped as empty,
   and a later delta without it must not erase it: the wire repeats counters
   cumulatively but sends the gateway object once. *)
let test_gateway_only_delta_is_kept_across_later_deltas () =
  let _, state, events = idless_openai_tool_start () in
  let acc = Acc.create_stream_acc () in
  List.iter (Acc.accumulate_event acc) events;
  let terminal, _ =
    S.openai_chunk_to_events
      state
      { chunk_id = "gateway-only"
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
  let delta usage = MessageDelta { stop_reason = None; usage = Some usage } in
  List.iter
    (Acc.accumulate_event acc)
    [ delta { empty_delta_usage with input_tokens = Some 7; output_tokens = Some 3 }
    ; delta { empty_delta_usage with gateway_spend = Some expected_gateway_spend }
    ; delta { empty_delta_usage with output_tokens = Some 4 }
    ];
  match Acc.finalize_stream_acc acc with
  | Ok { telemetry = Some tel; usage = Some usage; _ } ->
    Alcotest.(check (option gateway_spend_testable))
      "the gateway-only delta survives the token deltas around it"
      (Some expected_gateway_spend) tel.reported_gateway_spend;
    Alcotest.(check int) "earlier input count is kept" 7 usage.input_tokens;
    Alcotest.(check int) "the later output count replaces the earlier one" 4 usage.output_tokens
  | Ok _ -> Alcotest.fail "expected telemetry and usage on the stream response"
  | Error _ -> Alcotest.fail "expected the stream to finalize"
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

let test_parse_reasoning_chunk () =
  let data =
    {|{"id":"c-r","model":"qwen","choices":[{"index":0,"delta":{"reasoning_content":"Let me think"},"finish_reason":null}]}|}
  in
  match
    OW.parse_openai_sse_chunk
      ~streaming_reasoning:(RD.Delta_field "reasoning_content")
      data
  with
  | OW.Openai_chunk chunk ->
    Alcotest.(check (option string))
      "reasoning"
      (Some "Let me think")
      chunk.delta_reasoning;
    Alcotest.(check (option string)) "no content" None chunk.delta_content
  | OW.Openai_done | OW.Openai_empty | OW.Openai_provider_error _
  | OW.Openai_parse_failed _
  | OW.Openai_undeclared_reasoning_member _
    -> Alcotest.fail "expected OpenAI chunk"
;;

(* ollama.com /v1 spells the member [reasoning]; a row that declares it reads
   it. There is no second member to fall through to. *)
let test_parse_declared_ollama_reasoning_member () =
  let data =
    {|{"id":"c-ollama","model":"qwen3.5:397b","choices":[{"index":0,"delta":{"reasoning":"Ollama thinking"},"finish_reason":null}]}|}
  in
  match OW.parse_openai_sse_chunk ~streaming_reasoning:(RD.Delta_field "reasoning") data with
  | OW.Openai_chunk chunk ->
    Alcotest.(check (option string))
      "declared reasoning member"
      (Some "Ollama thinking")
      chunk.delta_reasoning;
    Alcotest.(check (option string)) "no content" None chunk.delta_content
  | OW.Openai_done | OW.Openai_empty | OW.Openai_provider_error _
  | OW.Openai_parse_failed _
  | OW.Openai_undeclared_reasoning_member _
    -> Alcotest.fail "expected OpenAI chunk"
;;

(* F111. The row declares [delta:reasoning] and the wire sends
   [reasoning_content]. On origin/main the parser fell through to the other
   documented spelling and accepted the chunk, which is how a misdeclared
   catalog row stayed misdeclared. Now the declared member is the only one
   read and the mismatch is the typed [Openai_undeclared_reasoning_member]
   observation, carrying both names and the raw chunk. *)
let test_parse_undeclared_reasoning_member_is_typed () =
  let data =
    {|{"id":"c-undeclared","model":"qwen","choices":[{"index":0,"delta":{"reasoning_content":"pondering"},"finish_reason":null}]}|}
  in
  let parsed =
    OW.parse_openai_sse_chunk ~streaming_reasoning:(RD.Delta_field "reasoning") data
  in
  match parsed with
  | OW.Openai_undeclared_reasoning_member { declared; member; raw } ->
    Alcotest.(check string) "declared member" "reasoning" declared;
    Alcotest.(check string) "undeclared member" "reasoning_content" member;
    Alcotest.(check string) "raw chunk kept" data raw;
    let events, _tel =
      S.openai_sse_parse_result_to_events (S.create_openai_stream_state ()) parsed
    in
    (match events with
     | [ SSEUndeclaredReasoningMember { declared; member; raw } ] ->
       Alcotest.(check string) "event declared member" "reasoning" declared;
       Alcotest.(check string) "event undeclared member" "reasoning_content" member;
       Alcotest.(check string) "event raw" data raw
     | _ -> Alcotest.fail "expected only SSEUndeclaredReasoningMember");
    (* The accumulator still records the attempt as a parse failure, with the
       reason text it carried before the event was typed. *)
    let acc = Acc.create_stream_acc () in
    (match List.map (Acc.resolve_event acc) events with
     | [ Stream_event_rejected _ ] -> ()
     | _ -> Alcotest.fail "expected the accumulator to reject the one event");
    (match Acc.failure acc with
     | Some (Stream_parse_failed { reason; raw }) ->
       Alcotest.(check string)
         "accumulated reason names both members"
         "undeclared_reasoning_member:reasoning_content:declared:reasoning"
         reason;
       Alcotest.(check string) "accumulated raw" data raw
     | _ -> Alcotest.fail "expected Stream_parse_failed from the accumulator")
  | OW.Openai_chunk _ | OW.Openai_done | OW.Openai_empty | OW.Openai_provider_error _
  | OW.Openai_parse_failed _ ->
    Alcotest.fail "expected Openai_undeclared_reasoning_member"
;;

(* OpenCode Go routes deepseek-v4.1-flash to upstreams that spell the
   reasoning member differently. This chunk came from the gateway on
   2026-12-18, and the attempt failed on it while the row declared only
   [reasoning_content]. Only its three-letter reasoning text is replaced. *)
let opencode_upstream_reasoning_chunk =
  {|{"id":"chatcmpl-704de8c0-a871-4c4c-aa74-a754701e692c","object":"chat.completion.chunk","created":1797586625,"model":"deepseek-v4.1-flash","choices":[{"index":0,"finish_reason":null,"delta":{"reasoning":"The"}}]}|}
;;

let either_member_row_streaming () =
  match
    Llm_provider.Capability_vocab.reasoning_streaming_format_of_string
      "delta:reasoning_content|reasoning"
  with
  | Some (Llm_provider.Capability_vocab.Delta_reasoning_field_either { replayed; also_read })
    -> RD.Delta_field_either { replayed; also_read }
  | Some _ | None -> Alcotest.fail "delta:<field>|<field> did not parse to the either form"
;;

let delta_reasoning_of parsed =
  match parsed with
  | OW.Openai_chunk chunk -> chunk.delta_reasoning
  | OW.Openai_done | OW.Openai_empty | OW.Openai_provider_error _
  | OW.Openai_parse_failed _
  | OW.Openai_undeclared_reasoning_member _ -> Alcotest.fail "expected OpenAI chunk"
;;

let test_parse_either_member_row_reads_both_upstream_spellings () =
  let streaming_reasoning = either_member_row_streaming () in
  let parse data = OW.parse_openai_sse_chunk ~streaming_reasoning data in
  Alcotest.(check (option string))
    "the chunk that failed in production is read"
    (Some "The")
    (delta_reasoning_of (parse opencode_upstream_reasoning_chunk));
  Alcotest.(check (option string))
    "the documented member is read"
    (Some "pondering")
    (delta_reasoning_of
       (parse
          {|{"id":"c-doc","model":"deepseek-v4.1-flash","choices":[{"index":0,"delta":{"reasoning_content":"pondering"},"finish_reason":null}]}|}));
  Alcotest.(check (option string))
    "a delta carrying both members is read once, first member first"
    (Some "first")
    (delta_reasoning_of
       (parse
          {|{"id":"c-both","model":"deepseek-v4.1-flash","choices":[{"index":0,"delta":{"reasoning_content":"first","reasoning":"second"},"finish_reason":null}]}|}));
  Alcotest.(check (option string))
    "spacing under the second member stays the stream's own slice"
    (Some "\n")
    (delta_reasoning_of
       (parse
          {|{"id":"c-space","model":"deepseek-v4.1-flash","choices":[{"index":0,"delta":{"reasoning":"\n"},"finish_reason":null}]}|}))
;;

(* The either form names two different members and nothing else. A repeated
   name or a third name is a typo in the catalog, refused at load. *)
let test_either_member_declaration_refuses_typos () =
  let parse = Llm_provider.Capability_vocab.reasoning_streaming_format_of_string in
  List.iter
    (fun raw ->
       match parse raw with
       | None -> ()
       | Some _ -> Alcotest.failf "%S should not parse" raw)
    [ "delta:reasoning|reasoning"
    ; "delta:reasoning_content|reasoning|thinking"
    ; "delta:|reasoning"
    ; "delta:reasoning_content|"
    ; "delta_details:reasoning_content|reasoning"
    ];
  match parse "delta:reasoning_content" with
  | Some (Llm_provider.Capability_vocab.Delta_reasoning_field "reasoning_content") -> ()
  | Some _ | None -> Alcotest.fail "a single member still parses to the one-member form"
;;

(* A blank declared member does not fall through either: the text under the
   other spelling is the same misdeclaration. *)
let test_parse_blank_declared_member_does_not_fall_through () =
  let data =
    {|{"id":"c-blank","model":"qwen","choices":[{"index":0,"delta":{"reasoning_content":"  ","reasoning":"actual thinking"},"finish_reason":null}]}|}
  in
  match
    OW.parse_openai_sse_chunk
      ~streaming_reasoning:(RD.Delta_field "reasoning_content")
      data
  with
  | OW.Openai_undeclared_reasoning_member { declared; member; _ } ->
    Alcotest.(check string) "declared member" "reasoning_content" declared;
    Alcotest.(check string) "undeclared member" "reasoning" member
  | OW.Openai_chunk _ | OW.Openai_done | OW.Openai_empty | OW.Openai_provider_error _
  | OW.Openai_parse_failed _ ->
    Alcotest.fail "expected Openai_undeclared_reasoning_member"
;;

(* The slices around a glued spot in a live GLM-5.3 journal ("red2.",
   "showed15"): the newline and the space arrive as their own slices, and the
   reasoning text keeps them. [""] still adds nothing. *)
let test_spacing_slices_stay_in_reasoning_text () =
  let slice text =
    Printf.sprintf
      {|{"id":"c-glm","model":"glm-5.3","choices":[{"index":0,"delta":{"reasoning_content":%s},"finish_reason":null}]}|}
      (Yojson.Safe.to_string (`String text))
  in
  let state = S.create_openai_stream_state ~provider:"glm" ~model:"glm-5.3" () in
  let thinking =
    [ " red"; "\n"; "2."; ""; " "; "showed" ]
    |> List.concat_map (fun text ->
      let parsed =
        OW.parse_openai_sse_chunk
          ~streaming_reasoning:(RD.Delta_field "reasoning_content")
          (slice text)
      in
      let events, _telemetry = S.openai_sse_parse_result_to_events state parsed in
      List.filter_map
        (function
          | ContentBlockDelta { delta = ThinkingDelta text; _ } -> Some text
          | _ -> None)
        events)
    |> String.concat ""
  in
  Alcotest.(check string) "reasoning text" " red\n2. showed" thinking
;;

(* The same slice under the declared member of a split-details row, and as
   the text of a mirrored detail. *)
let test_spacing_slice_stays_in_split_reasoning_details () =
  let data =
    {|{"id":"c-minimax","model":"minimax-m3","choices":[{"index":0,"delta":{"reasoning_content":"\n","reasoning_details":[{"type":"text","text":" "}]},"finish_reason":null}]}|}
  in
  match
    OW.parse_openai_sse_chunk
      ~streaming_reasoning:(RD.Delta_field_and_details "reasoning_content")
      data
  with
  | OW.Openai_chunk { delta_reasoning_details = Some { delta_reasoning_content; delta_details }; _ }
    ->
    Alcotest.(check (option string)) "reasoning content" (Some "\n") delta_reasoning_content;
    (match delta_details with
     | [ detail ] -> Alcotest.(check (option string)) "detail text" (Some " ") detail.text
     | _ -> Alcotest.fail "expected one reasoning detail")
  | OW.Openai_chunk { delta_reasoning_details = None; _ } ->
    Alcotest.fail "the spacing slice was dropped"
  | OW.Openai_done | OW.Openai_empty | OW.Openai_provider_error _
  | OW.Openai_parse_failed _
  | OW.Openai_undeclared_reasoning_member _ -> Alcotest.fail "expected OpenAI chunk"
;;

let test_parse_reasoning_uses_dialect_delta_field () =
  let data =
    {|{"id":"c-dialect","model":"dialect","choices":[{"index":0,"delta":{"reasoning_content":"wrong","reasoning":"selected"},"finish_reason":null}]}|}
  in
  match
    OW.parse_openai_sse_chunk ~streaming_reasoning:(RD.Delta_field "reasoning") data
  with
  | OW.Openai_chunk chunk ->
    Alcotest.(check (option string))
      "dialect-selected reasoning"
      (Some "selected")
      chunk.delta_reasoning
  | OW.Openai_done | OW.Openai_empty | OW.Openai_provider_error _
  | OW.Openai_parse_failed _
  | OW.Openai_undeclared_reasoning_member _
    -> Alcotest.fail "expected OpenAI chunk"
;;

let test_parse_reasoning_respects_no_streaming_dialect () =
  let data =
    {|{"id":"c-none","model":"dialect","choices":[{"index":0,"delta":{"reasoning_content":"hidden"},"finish_reason":null}]}|}
  in
  match OW.parse_openai_sse_chunk ~streaming_reasoning:RD.No_streaming_reasoning data with
  | OW.Openai_chunk chunk ->
    Alcotest.(check (option string)) "no reasoning" None chunk.delta_reasoning
  | OW.Openai_done | OW.Openai_empty | OW.Openai_provider_error _
  | OW.Openai_parse_failed _
  | OW.Openai_undeclared_reasoning_member _
    -> Alcotest.fail "expected OpenAI chunk"
;;

let test_parse_minimax_split_reasoning_details () =
  let data =
    {|{"id":"c-minimax","model":"minimax-m3","choices":[{"index":0,"delta":{"reasoning_content":"inspect schema","reasoning_details":[{"type":"text","text":"inspect schema"}]},"finish_reason":null}]}|}
  in
  match OW.parse_openai_sse_chunk ~streaming_reasoning:(RD.Delta_field_and_details "reasoning_content") data with
  | OW.Openai_chunk chunk ->
    Alcotest.(check (option string)) "no visible content" None chunk.delta_content;
    Alcotest.(check (option string)) "legacy reasoning unused" None chunk.delta_reasoning;
    (match chunk.delta_reasoning_details with
     | Some { delta_reasoning_content; delta_details } ->
       Alcotest.(check (option string))
         "reasoning content"
         (Some "inspect schema")
         delta_reasoning_content;
       (match delta_details with
        | [ detail ] ->
          Alcotest.(check (option string))
            "detail text"
            (Some "inspect schema")
            detail.text
        | _ -> Alcotest.fail "expected one reasoning detail")
     | None -> Alcotest.fail "expected typed reasoning_details delta")
  | OW.Openai_done | OW.Openai_empty | OW.Openai_provider_error _
  | OW.Openai_parse_failed _
  | OW.Openai_undeclared_reasoning_member _
    -> Alcotest.fail "expected OpenAI chunk"
;;

(* The OpenRouter shape the [delta_details:<field>] declaration exists for.
   Verbatim first delta of a live gpt-5.5 stream (2026-09-10,
   evidence/task-openrouter-support/probe-gpt55-stream.json, blob truncated):
   the readable member is null and the only reasoning artifact is the
   encrypted item beside it. A "delta:reasoning" row reads the null and
   reports no reasoning at all. *)
let test_parse_openrouter_encrypted_details_without_text () =
  let data =
    {|{"id":"c-or","model":"openai/gpt-5.5","choices":[{"index":0,"delta":{"content":"","role":"assistant","reasoning":null,"reasoning_details":[{"type":"reasoning.encrypted","data":"gAAAAAB...","format":"openai-responses-v1","id":"rs_0ae676d9","index":0}]},"finish_reason":null}]}|}
  in
  match
    OW.parse_openai_sse_chunk
      ~streaming_reasoning:(RD.Delta_field_and_details "reasoning")
      data
  with
  | OW.Openai_chunk chunk ->
    Alcotest.(check (option string)) "no readable text" None chunk.delta_reasoning;
    (match chunk.delta_reasoning_details with
     | Some { delta_reasoning_content; delta_details } ->
       Alcotest.(check (option string))
         "null text stays absent"
         None
         delta_reasoning_content;
       (match delta_details with
        | [ detail ] ->
          Alcotest.(check (option string)) "encrypted item carries no text" None detail.text;
          Alcotest.(check string)
            "raw item preserved"
            "reasoning.encrypted"
            (Yojson.Safe.Util.member "type" detail.raw |> Yojson.Safe.Util.to_string)
        | _ -> Alcotest.fail "expected one reasoning detail")
     | None -> Alcotest.fail "expected the encrypted item to survive as a typed delta")
  | OW.Openai_done | OW.Openai_empty | OW.Openai_provider_error _
  | OW.Openai_parse_failed _
  | OW.Openai_undeclared_reasoning_member _
    -> Alcotest.fail "expected OpenAI chunk"
;;

(* The same declaration on a model that streams both halves: the text rides
   the declared member (OpenRouter spells it [reasoning], not
   [reasoning_content]) and the mirrored item rides beside it. *)
let test_parse_openrouter_reads_declared_field_and_details () =
  let data =
    {|{"id":"c-or2","model":"z-ai/glm-5.3","choices":[{"index":0,"delta":{"reasoning":"17*23","reasoning_details":[{"type":"reasoning.text","text":"17*23"}]},"finish_reason":null}]}|}
  in
  match
    OW.parse_openai_sse_chunk
      ~streaming_reasoning:(RD.Delta_field_and_details "reasoning")
      data
  with
  | OW.Openai_chunk chunk ->
    (match chunk.delta_reasoning_details with
     | Some { delta_reasoning_content; delta_details } ->
       Alcotest.(check (option string))
         "declared field read"
         (Some "17*23")
         delta_reasoning_content;
       Alcotest.(check int) "one detail" 1 (List.length delta_details)
     | None -> Alcotest.fail "expected typed reasoning_details delta")
  | OW.Openai_done | OW.Openai_empty | OW.Openai_provider_error _
  | OW.Openai_parse_failed _
  | OW.Openai_undeclared_reasoning_member _
    -> Alcotest.fail "expected OpenAI chunk"
;;

(* Without the details half the same payload loses the encrypted item; this is
   the regression the axis extension closes, pinned so a later simplification
   back to [Delta_field] shows up as a failure instead of silence. *)
let test_plain_delta_field_drops_openrouter_details () =
  let data =
    {|{"id":"c-or3","model":"openai/gpt-5.5","choices":[{"index":0,"delta":{"reasoning":null,"reasoning_details":[{"type":"reasoning.encrypted","data":"gAAAAAB...","format":"openai-responses-v1"}]},"finish_reason":null}]}|}
  in
  match
    OW.parse_openai_sse_chunk ~streaming_reasoning:(RD.Delta_field "reasoning") data
  with
  | OW.Openai_chunk chunk ->
    Alcotest.(check (option string)) "no text" None chunk.delta_reasoning;
    Alcotest.(check bool)
      "plain delta field carries no details"
      true
      (Option.is_none chunk.delta_reasoning_details)
  | OW.Openai_done | OW.Openai_empty | OW.Openai_provider_error _
  | OW.Openai_parse_failed _
  | OW.Openai_undeclared_reasoning_member _
    -> Alcotest.fail "expected OpenAI chunk"
;;

let expect_split_parse_failed label expected_reason data =
  let parsed =
    OW.parse_openai_sse_chunk ~streaming_reasoning:(RD.Delta_field_and_details "reasoning_content") data
  in
  match parsed with
  | OW.Openai_parse_failed { reason; raw } ->
    Alcotest.(check string) (label ^ " reason") expected_reason reason;
    Alcotest.(check string) (label ^ " raw") data raw;
    let events, _tel =
      S.openai_sse_parse_result_to_events (S.create_openai_stream_state ()) parsed
    in
    (match events with
     | [ SSEParseFailed { reason; raw } ] ->
       Alcotest.(check string) (label ^ " event reason") expected_reason reason;
       Alcotest.(check string) (label ^ " event raw") data raw
     | _ -> Alcotest.fail (label ^ ": expected only SSEParseFailed"))
  | OW.Openai_chunk _
  | OW.Openai_done
  | OW.Openai_empty
  | OW.Openai_provider_error _
  | OW.Openai_undeclared_reasoning_member _ ->
    Alcotest.fail (label ^ ": expected parse failure")
;;

let test_parse_minimax_split_malformed_details_fails_closed () =
  expect_split_parse_failed
    "non-list details"
    "malformed_delta_reasoning_details:not_list"
    {|{"id":"c-minimax","model":"minimax-m3","choices":[{"index":0,"delta":{"reasoning_details":{"text":"bad"}},"finish_reason":null}]}|}
;;

let test_parse_minimax_split_malformed_detail_item_fails_closed () =
  expect_split_parse_failed
    "non-object detail"
    "malformed_delta_reasoning_details:index:0:not_object"
    {|{"id":"c-minimax","model":"minimax-m3","choices":[{"index":0,"delta":{"reasoning_details":["bad"]},"finish_reason":null}]}|}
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

let test_responses_non_object_frame_is_parse_failure () =
  let state =
    S.create_openai_stream_state ~provider:"openai_compat" ~model:"gpt-5.5" ()
  in
  (* Valid JSON that is not an object: Util.member raises Type_error, which
     must surface as SSEParseFailed instead of escaping the parser (#2632). *)
  List.iter
    (fun frame ->
       match S.responses_sse_to_events state (Some "response.created") frame with
       | [ SSEParseFailed { raw; reason } ], None ->
         Alcotest.(check string) "raw preserved" frame raw;
         Alcotest.(check bool) "reason non-empty" true (String.length reason > 0)
       | _ -> Alcotest.fail ("non-object frame must fail closed: " ^ frame))
    [ "null"; "[]"; "42" ]
;;

let test_responses_prompt_progress () =
  let state = S.create_openai_stream_state ~provider:"openai_compat" ~model:"local-model" () in
  let decode name frame = S.responses_sse_to_events state (Some name) frame |> fst in
  ignore (decode "response.created"
    {|{"response":{"id":"resp-local","model":"local-model","status":"in_progress"}}|});
  let progress response_id processed_tokens total_tokens =
    Printf.sprintf
      {|{"response_id":%S,"processed_tokens":%d,"total_tokens":%d}|}
      response_id processed_tokens total_tokens
    |> decode "response.prompt_progress"
  in
  let expected =
    PromptProgress (Processing_prompt { response_id = "resp-local"; processed_tokens = 16; total_tokens = 26 })
  in
  Alcotest.(check bool) "provider counts with matching response" true
    (progress "resp-local" 16 26 = [ expected ]);
  Alcotest.(check bool) "progress is not generated content" false
    (S.sse_event_is_first_token_signal expected);
  List.iter (fun updates -> Alcotest.(check int) "invalid progress ignored" 0 (List.length updates))
    [ progress "another-response" 16 26
    ; progress "resp-local" (-1) 26
    ; progress "resp-local" 27 26
    ; progress "resp-local" 0 0
    ];
  Alcotest.(check int) "provider generation telemetry is not a protocol error" 0
    (List.length (decode "response.generation_progress" {|{"response_id":"resp-local","output_tokens":1}|}))
;;

let test_responses_stream_cache_write_and_reasoning_tokens () =
  let state =
    S.create_openai_stream_state ~provider:"openai_compat" ~model:"gpt-5.6-sol" ()
  in
  let acc = Acc.create_stream_acc () in
  let feed event_type frame =
    let events, _ = S.responses_sse_to_events state (Some event_type) frame in
    List.iter (Acc.accumulate_event acc) events
  in
  feed
    "response.created"
    {|{"type":"response.created","response":{"id":"resp_sse_1","model":"gpt-5.6-sol","status":"in_progress","usage":null}}|}
  ;
  feed
    "response.output_text.delta"
    {|{"type":"response.output_text.delta","output_index":0,"content_index":0,"delta":"ok"}|}
  ;
  feed
    "response.completed"
    {|{"type":"response.completed","response":{"id":"resp_sse_1","model":"gpt-5.6-sol","status":"completed","output":[{"type":"message","role":"assistant","content":[{"type":"output_text","text":"ok"}]}],"usage":{"input_tokens":1600,"output_tokens":200,"input_tokens_details":{"cached_tokens":1000,"cache_write_tokens":320,"cache_write_tokens_details":{"ttl_30m_tokens":120,"ttl_12h_tokens":200}},"output_tokens_details":{"reasoning_tokens":64}}}}|}
  ;
  (match Acc.finalize_stream_acc acc with
   | Ok { usage = Some u; telemetry = Some tel; _ } ->
     Alcotest.(check int) "responses sse input" 1600 u.input_tokens;
     Alcotest.(check int) "responses sse output" 200 u.output_tokens;
     Alcotest.(check int) "responses sse cache_read" 1000 u.cache_read_input_tokens;
     Alcotest.(check int) "responses sse cache_write" 320 u.cache_creation_input_tokens;
     Alcotest.(check (option int)) "responses sse reasoning_tokens" (Some 64) tel.reasoning_tokens;
     (match tel.cache_write_breakdown with
      | Some breakdown ->
        Alcotest.(check int) "responses sse 30m writes" 120 breakdown.provider_default_input_tokens;
        Alcotest.(check int) "responses sse 1h writes" 0 breakdown.one_hour_input_tokens;
        Alcotest.(check int) "responses sse 12h writes" 200 breakdown.twelve_hour_input_tokens
      | None -> Alcotest.fail "expected responses sse cache-write breakdown")
   | Ok _ -> Alcotest.fail "expected finalized responses usage and telemetry"
   | Error _ -> Alcotest.fail "responses stream with usage details must finalize");
  (* Non-int detail values degrade to None without failing the terminal SSE frame. *)
  let tolerant_state =
    S.create_openai_stream_state ~provider:"openai_compat" ~model:"gpt-5.6-sol" ()
  in
  let tolerant_acc = Acc.create_stream_acc () in
  let feed_tolerant event_type frame =
    let events, _ = S.responses_sse_to_events tolerant_state (Some event_type) frame in
    List.iter (Acc.accumulate_event tolerant_acc) events
  in
  feed_tolerant
    "response.created"
    {|{"type":"response.created","response":{"id":"resp_sse_2","model":"gpt-5.6-sol","status":"in_progress","usage":null}}|}
  ;
  feed_tolerant
    "response.output_text.delta"
    {|{"type":"response.output_text.delta","output_index":0,"content_index":0,"delta":"ok"}|}
  ;
  feed_tolerant
    "response.completed"
    {|{"type":"response.completed","response":{"id":"resp_sse_2","model":"gpt-5.6-sol","status":"completed","output":[{"type":"message","role":"assistant","content":[{"type":"output_text","text":"ok"}]}],"usage":{"input_tokens":100,"output_tokens":20,"input_tokens_details":{"cached_tokens":10,"cache_write_tokens":"n/a"},"output_tokens_details":{"reasoning_tokens":"n/a"}}}}|}
  ;
  match Acc.finalize_stream_acc tolerant_acc with
  | Ok { usage = Some u; telemetry = Some tel; _ } ->
    Alcotest.(check int) "tolerant cache_read" 10 u.cache_read_input_tokens;
    Alcotest.(check int) "tolerant bad cache_write defaults to 0" 0 u.cache_creation_input_tokens;
    Alcotest.(check (option int)) "tolerant bad reasoning_tokens stays None" None tel.reasoning_tokens
  | Ok _ -> Alcotest.fail "expected tolerant finalized responses usage and telemetry"
  | Error _ -> Alcotest.fail "non-int detail must not fail terminal responses frame"
;;

(* A usage object whose [input_tokens_details] is null reports no cache
   detail; decoding it must not raise (task-4464, #56680). *)
let test_responses_stream_null_input_tokens_details () =
  let state =
    S.create_openai_stream_state ~provider:"openai_compat" ~model:"gpt-5.6-sol" ()
  in
  let acc = Acc.create_stream_acc () in
  let feed event_type frame =
    let events, _ = S.responses_sse_to_events state (Some event_type) frame in
    List.iter (Acc.accumulate_event acc) events
  in
  feed
    "response.output_text.delta"
    {|{"type":"response.output_text.delta","output_index":0,"content_index":0,"delta":"ok"}|}
  ;
  feed
    "response.completed"
    {|{"type":"response.completed","response":{"id":"resp_sse_3","model":"gpt-5.6-sol","status":"completed","output":[{"type":"message","role":"assistant","content":[{"type":"output_text","text":"ok"}]}],"usage":{"input_tokens":30,"output_tokens":4,"input_tokens_details":null}}}|}
  ;
  match Acc.finalize_stream_acc acc with
  | Ok { usage = Some u; telemetry; _ } ->
    Alcotest.(check int) "null details input" 30 u.input_tokens;
    Alcotest.(check int) "null details cache_read" 0 u.cache_read_input_tokens;
    Alcotest.(check int) "null details cache_write" 0 u.cache_creation_input_tokens;
    (match telemetry with
     | Some tel ->
       Alcotest.(check bool)
         "null details no breakdown"
         true
         (Option.is_none tel.cache_write_breakdown)
     | None -> ())
  | Ok { usage = None; _ } -> Alcotest.fail "expected finalized usage"
  | Error _ -> Alcotest.fail "null input_tokens_details must not fail the terminal frame"
;;

let test_responses_stream_reasoning_tool_and_terminal () =
  let state =
    S.create_openai_stream_state ~provider:"openai_compat" ~model:"gpt-5.5" ()
  in
  let events1, _ =
    S.responses_sse_to_events
      state
      (Some "response.created")
      {|{"type":"response.created","response":{"id":"resp_1","model":"gpt-5.5","status":"in_progress","usage":null}}|}
  in
  (match events1 with
   | [ MessageStart { id; model; usage } ] ->
     Alcotest.(check string) "id" "resp_1" id;
     Alcotest.(check string) "model" "gpt-5.5" model;
     Alcotest.(check bool) "usage absent" true (Option.is_none usage)
   | _ -> Alcotest.fail "expected MessageStart");
  let events2, _ =
    S.responses_sse_to_events
      state
      (Some "response.reasoning_summary_text.delta")
      {|{"type":"response.reasoning_summary_text.delta","item_id":"rs_1","output_index":0,"summary_index":0,"delta":"Need a lookup."}|}
  in
  (match events2 with
   | [ ContentBlockStart { index = 0; content_type = "thinking"; _ }
     ; ContentBlockDelta { index = 0; delta = ThinkingDelta "Need a lookup." }
     ] -> ()
   | _ -> Alcotest.fail "expected reasoning start+delta");
  let events3, _ =
    S.responses_sse_to_events
      state
      (Some "response.output_item.added")
      {|{"type":"response.output_item.added","output_index":1,"item":{"id":"fc_1","type":"function_call","call_id":"call_lookup","name":"lookup","arguments":""}}|}
  in
  (match events3 with
   | [ ContentBlockStart
         { index = 1
         ; content_type = "tool_use"
         ; tool_id = Some "call_lookup"
         ; tool_name = Some "lookup"
         }
     ] -> ()
   | _ -> Alcotest.fail "expected tool start");
  let events4, _ =
    S.responses_sse_to_events
      state
      (Some "response.function_call_arguments.delta")
      {|{"type":"response.function_call_arguments.delta","output_index":1,"item_id":"fc_1","delta":"{\"q\":\"weather\"}"}|}
  in
  (match events4 with
   | [ ContentBlockDelta { index = 1; delta = InputJsonDelta "{\"q\":\"weather\"}" } ] ->
     ()
   | _ -> Alcotest.fail "expected function arguments delta");
  let events5, _ =
    S.responses_sse_to_events
      state
      (Some "response.completed")
      {|{"type":"response.completed","response":{"id":"resp_1","model":"gpt-5.5","status":"completed","output":[{"id":"rs_1","type":"reasoning","summary":[{"type":"summary_text","text":"Need a lookup."}],"encrypted_content":"enc_reasoning_1"},{"id":"fc_1","type":"function_call","call_id":"call_lookup","name":"lookup","arguments":"{\"q\":\"weather\"}"}],"usage":{"input_tokens":12,"output_tokens":8,"input_tokens_details":{"cached_tokens":2}}}}|}
  in
  match events5 with
  | [ ContentBlockDelta
        { index = 0; delta = RedactedThinkingSnapshot raw_reasoning }
    ; ContentBlockDelta
        { index = 1; delta = InputJsonSnapshot "{\"q\":\"weather\"}" }
    ; ResponsesOutputItems
        [ (Response_replay.Reasoning, [ 0 ])
        ; (Response_replay.Function_call, [ 1 ])
        ]
    ; MessageDelta { stop_reason = Some StopToolUse; usage = Some usage }
    ; MessageStop
    ] ->
    let reasoning = Yojson.Safe.from_string raw_reasoning in
    Alcotest.(check string)
      "reasoning type"
      "reasoning"
      (Yojson.Safe.Util.member "type" reasoning |> Yojson.Safe.Util.to_string);
    Alcotest.(check string)
      "encrypted reasoning"
      "enc_reasoning_1"
      (Yojson.Safe.Util.member "encrypted_content" reasoning |> Yojson.Safe.Util.to_string);
    Alcotest.(check (option int)) "input tokens" (Some 12) usage.input_tokens;
    Alcotest.(check (option int)) "output tokens" (Some 8) usage.output_tokens;
    Alcotest.(check (option int)) "cache read" (Some 2) usage.cache_read_input_tokens
  | _ -> Alcotest.fail "expected redacted reasoning carrier, output groups, and terminal StopToolUse"
;;

let test_responses_stream_idless_tool_identity_matches_final_response () =
  let state =
    S.create_openai_stream_state ~provider:"openai_compat" ~model:"responses-model" ()
  in
  let acc = Acc.create_stream_acc () in
  let feed event_type data =
    let events, _ = S.responses_sse_to_events state (Some event_type) data in
    List.iter (Acc.accumulate_event acc) events;
    events
  in
  let _ =
    feed
      "response.created"
      {|{"type":"response.created","response":{"id":"resp","model":"responses-model","status":"in_progress","usage":null}}|}
  in
  let added =
    feed
      "response.output_item.added"
      {|{"type":"response.output_item.added","output_index":0,"item":{"type":"function_call","name":"lookup","arguments":""}}|}
  in
  let start_id =
    match added with
    | [ ContentBlockStart { index = 0; content_type = "tool_use"; tool_id = Some id; _ } ]
      -> id
    | _ -> Alcotest.fail "expected an AGENT_CORE identity on the Responses tool start"
  in
  let _ =
    feed
      "response.function_call_arguments.delta"
      {|{"type":"response.function_call_arguments.delta","output_index":0,"delta":"{\"q\":\"weather\"}"}|}
  in
  let _ =
    feed
      "response.completed"
      {|{"type":"response.completed","response":{"id":"resp","model":"responses-model","status":"completed","output":[{"type":"function_call","name":"lookup","arguments":"{\"q\":\"weather\"}"}],"usage":{"input_tokens":1,"output_tokens":1}}}|}
  in
  match Acc.finalize_stream_acc acc with
  | Ok { content = [ ToolUse { id; name = "lookup"; _ } ]; _ } ->
    Alcotest.(check string) "Responses start and final identity" start_id id
  | Ok _ -> Alcotest.fail "expected one Responses ToolUse"
  | Error _ -> Alcotest.fail "expected id-less Responses tool stream to finalize"
;;

let test_responses_stream_item_id_is_not_tool_identity () =
  let state = S.create_openai_stream_state () in
  let events, _ =
    S.responses_sse_to_events
      state
      (Some "response.output_item.added")
      {|{"type":"response.output_item.added","output_index":0,"item":{"id":"fc_item_only","type":"function_call","name":"lookup","arguments":""}}|}
  in
  match events with
  | [ ContentBlockStart
        { index = 0; content_type = "tool_use"; tool_id = Some tool_id; _ }
    ] ->
    Alcotest.(check bool)
      "output item id is not reused as call identity"
      true
      (not (String.equal tool_id "fc_item_only"));
    Alcotest.(check bool)
      "id-less call receives AGENT_CORE identity"
      true
      (String.starts_with ~prefix:"call_agent_core_" tool_id)
  | _ -> Alcotest.fail "expected one identified Responses tool start"
;;

let test_responses_stream_arguments_delta_preserves_call_id () =
  let state = S.create_openai_stream_state () in
  let events, _ =
    S.responses_sse_to_events
      state
      (Some "response.function_call_arguments.delta")
      {|{"type":"response.function_call_arguments.delta","output_index":0,"item_id":"fc_item","call_id":"call_native","delta":"{}"}|}
  in
  match events with
  | [ ContentBlockStart
        { index = 0
        ; content_type = "tool_use"
        ; tool_id = Some "call_native"
        ; tool_name = None
        }
    ; ContentBlockDelta { index = 0; delta = InputJsonDelta "{}" }
    ] -> ()
  | _ -> Alcotest.fail "expected delta call_id to identify its tool block"
;;

let test_responses_stream_hidden_reasoning_before_tool () =
  let state =
    S.create_openai_stream_state ~provider:"openai_compat" ~model:"gpt-5.5" ()
  in
  let events1, _ =
    S.responses_sse_to_events
      state
      (Some "response.output_item.added")
      {|{"type":"response.output_item.added","output_index":1,"item":{"id":"fc_1","type":"function_call","call_id":"call_lookup","name":"lookup","arguments":""}}|}
  in
  (match events1 with
   | [ ContentBlockStart { index = 0; content_type = "tool_use"; _ } ] -> ()
   | _ -> Alcotest.fail "expected tool block to allocate next available block index 0");
  let events2, _ =
    S.responses_sse_to_events
      state
      (Some "response.function_call_arguments.delta")
      {|{"type":"response.function_call_arguments.delta","output_index":1,"item_id":"fc_1","delta":"{\"q\":\"weather\"}"}|}
  in
  (match events2 with
   | [ ContentBlockDelta { index = 0; delta = InputJsonDelta "{\"q\":\"weather\"}" } ] ->
     ()
   | _ -> Alcotest.fail "expected function arguments delta at allocated block index 0");
  let events3, _ =
    S.responses_sse_to_events
      state
      (Some "response.completed")
      {|{"type":"response.completed","response":{"id":"resp_1","model":"gpt-5.5","status":"completed","output":[{"id":"rs_1","type":"reasoning","encrypted_content":"enc_hidden_1"},{"id":"fc_1","type":"function_call","call_id":"call_lookup","name":"lookup","arguments":"{\"q\":\"weather\"}"}],"usage":{"input_tokens":12,"output_tokens":8}}}|}
  in
  (match events3 with
   | [ ContentBlockStart
         { index = 1
         ; content_type = "redacted_thinking"
         ; tool_id = Some raw_reasoning
         ; tool_name = None
         }
     ; ContentBlockDelta
         { index = 0; delta = InputJsonSnapshot "{\"q\":\"weather\"}" }
     ; ResponsesOutputItems
         [ (Response_replay.Reasoning, [ 1 ])
         ; (Response_replay.Function_call, [ 0 ])
         ]
     ; MessageDelta { stop_reason = Some StopToolUse; usage = Some usage }
     ; MessageStop
     ] ->
     let reasoning = Yojson.Safe.from_string raw_reasoning in
     Alcotest.(check string)
       "encrypted reasoning"
       "enc_hidden_1"
       (Yojson.Safe.Util.member "encrypted_content" reasoning |> Yojson.Safe.Util.to_string);
     Alcotest.(check (option int)) "input tokens" (Some 12) usage.input_tokens;
     Alcotest.(check (option int)) "output tokens" (Some 8) usage.output_tokens
   | _ -> Alcotest.fail "expected hidden reasoning carrier and output group ordering before terminal");
  let acc = Acc.create_stream_acc () in
  Acc.accumulate_event acc (MessageStart { id = "resp_1"; model = "gpt-5.5"; usage = None });
  List.iter (Acc.accumulate_event acc) (events1 @ events2 @ events3);
  match Acc.finalize_stream_acc acc with
  | Ok { content = [ RedactedThinking _; ToolUse { id = "call_lookup"; name = "lookup"; _ } ]; _ } ->
    ()
  | Ok _ | Error _ ->
    Alcotest.fail "expected ResponsesOutputItems to restore native output_index order"
;;

let test_responses_stream_interleaved_reasoning_tool_text_finalizes () =
  let module Acc = Llm_provider.Complete_stream_acc in
  let state =
    S.create_openai_stream_state ~provider:"openai_compat" ~model:"gpt-5.5" ()
  in
  let acc = Acc.create_stream_acc () in
  let feed evt_type data =
    let events, _ = S.responses_sse_to_events state (Some evt_type) data in
    List.iter (Acc.accumulate_event acc) events
  in
  feed
    "response.created"
    {|{"type":"response.created","response":{"id":"resp_1","model":"gpt-5.5","status":"in_progress","usage":null}}|};
  feed
    "response.reasoning_summary_text.delta"
    {|{"type":"response.reasoning_summary_text.delta","item_id":"rs_1","output_index":0,"summary_index":0,"delta":"Need "}|};
  feed
    "response.output_item.added"
    {|{"type":"response.output_item.added","output_index":1,"item":{"id":"fc_1","type":"function_call","call_id":"call_lookup","name":"lookup","arguments":""}}|};
  feed
    "response.function_call_arguments.delta"
    {|{"type":"response.function_call_arguments.delta","output_index":1,"item_id":"fc_1","delta":"{\"q\":"}|};
  feed
    "response.output_text.delta"
    {|{"type":"response.output_text.delta","output_index":2,"delta":"visible"}|};
  feed
    "response.reasoning_summary_text.delta"
    {|{"type":"response.reasoning_summary_text.delta","item_id":"rs_1","output_index":0,"summary_index":0,"delta":"lookup."}|};
  feed
    "response.function_call_arguments.delta"
    {|{"type":"response.function_call_arguments.delta","output_index":1,"item_id":"fc_1","delta":"\"weather\"}"}|};
  feed
    "response.completed"
    {|{"type":"response.completed","response":{"id":"resp_1","model":"gpt-5.5","status":"completed","output":[{"id":"rs_1","type":"reasoning","summary":[{"type":"summary_text","text":"Need lookup."}],"encrypted_content":"enc_reasoning_1"},{"id":"fc_1","type":"function_call","call_id":"call_lookup","name":"lookup","arguments":"{\"q\":\"weather\"}"},{"id":"msg_1","type":"message","content":[{"type":"output_text","text":"visible"}]}],"usage":{"input_tokens":12,"output_tokens":8,"input_tokens_details":{"cached_tokens":2}}}}|};
  match Acc.finalize_stream_acc acc with
  | Error _ -> Alcotest.fail "expected finalized Responses interleaved stream"
  | Ok response ->
    Alcotest.(check string) "id" "resp_1" response.id;
    Alcotest.(check string) "model" "gpt-5.5" response.model;
    Alcotest.(check bool) "stop reason" true (response.stop_reason = StopToolUse);
    (match response.content with
     | [ RedactedThinking raw_reasoning
       ; ToolUse { id = "call_lookup"; name = "lookup"; input }
       ; Text "visible"
       ] ->
       let reasoning = Yojson.Safe.from_string raw_reasoning in
       Alcotest.(check string)
         "reasoning type"
         "reasoning"
         (Yojson.Safe.Util.member "type" reasoning |> Yojson.Safe.Util.to_string);
       Alcotest.(check string)
         "encrypted reasoning"
         "enc_reasoning_1"
         (Yojson.Safe.Util.member "encrypted_content" reasoning
          |> Yojson.Safe.Util.to_string);
       Alcotest.(check bool) "tool args" true (input = `Assoc [ "q", `String "weather" ])
     | _ ->
       Alcotest.fail "expected reasoning carrier, tool use, and visible text separated");
    (match response.usage with
     | Some usage ->
       Alcotest.(check int) "input tokens" 12 usage.input_tokens;
       Alcotest.(check int) "output tokens" 8 usage.output_tokens;
       Alcotest.(check int) "cache read" 2 usage.cache_read_input_tokens
     | None -> Alcotest.fail "expected terminal usage")
;;

(* Regression for the Codex P2 streaming follow-up (#2073): a Responses stream
   that emits a [function_call] whose arguments even parse as JSON, then
   terminates with [response.incomplete] (max_output_tokens), must finalize as
   [MaxTokens] with NO ToolUse. The drop is status-aware (keyed on the truncated
   stop reason), not JSON-parse-based — proving the streaming path
   (responses_sse_to_events -> accumulator -> finalize) matches the non-streaming
   parser. *)
let test_responses_stream_incomplete_drops_partial_tool () =
  let module Acc = Llm_provider.Complete_stream_acc in
  let state =
    S.create_openai_stream_state ~provider:"openai_compat" ~model:"gpt-5.5" ()
  in
  let acc = Acc.create_stream_acc () in
  let feed evt_type data =
    let events, _ = S.responses_sse_to_events state (Some evt_type) data in
    List.iter (Acc.accumulate_event acc) events
  in
  feed
    "response.created"
    {|{"type":"response.created","response":{"id":"resp_1","model":"gpt-5.5","status":"in_progress"}}|};
  feed
    "response.output_item.added"
    {|{"type":"response.output_item.added","output_index":0,"item":{"id":"fc_1","type":"function_call","call_id":"call_1","name":"get_weather","arguments":""}}|};
  feed
    "response.function_call_arguments.delta"
    {|{"type":"response.function_call_arguments.delta","output_index":0,"item_id":"fc_1","delta":"{\"city\":\"Paris\"}"}|};
  feed
    "response.incomplete"
    {|{"type":"response.incomplete","response":{"id":"resp_1","model":"gpt-5.5","status":"incomplete","incomplete_details":{"reason":"max_output_tokens"},"output":[{"id":"fc_1","type":"function_call","call_id":"call_1","name":"get_weather","arguments":"{\"city\":\"Paris\"}"}],"usage":{"input_tokens":12,"output_tokens":256}}}|};
  match Acc.finalize_stream_acc acc with
  | Error _ -> Alcotest.fail "expected Ok response for incomplete terminal"
  | Ok response ->
    Alcotest.(check bool)
      "incomplete max_output_tokens -> MaxTokens, not StopToolUse"
      true
      (response.stop_reason = MaxTokens);
    Alcotest.(check bool)
      "partial function_call dropped from streamed content"
      false
      (List.exists
         (function
           | Llm_provider.Types.ToolUse _ -> true
           | _ -> false)
         response.content)
;;

(* Companion to the max_output_tokens case: a [response.incomplete] for a
   non-token reason (content_filter) maps to [Unknown _], not [MaxTokens], yet the
   partial tool call must still be dropped. This proves the StreamIncomplete
   carry covers ALL incomplete reasons, not just MaxTokens. (#2073 follow-up.) *)
let test_responses_stream_incomplete_content_filter_drops_tool () =
  let module Acc = Llm_provider.Complete_stream_acc in
  let state =
    S.create_openai_stream_state ~provider:"openai_compat" ~model:"gpt-5.5" ()
  in
  let acc = Acc.create_stream_acc () in
  let feed evt_type data =
    let events, _ = S.responses_sse_to_events state (Some evt_type) data in
    List.iter (Acc.accumulate_event acc) events
  in
  feed
    "response.output_item.added"
    {|{"type":"response.output_item.added","output_index":0,"item":{"id":"fc_1","type":"function_call","call_id":"call_1","name":"get_weather","arguments":""}}|};
  feed
    "response.function_call_arguments.delta"
    {|{"type":"response.function_call_arguments.delta","output_index":0,"item_id":"fc_1","delta":"{\"city\":\"Paris\"}"}|};
  feed
    "response.incomplete"
    {|{"type":"response.incomplete","response":{"id":"resp_1","model":"gpt-5.5","status":"incomplete","incomplete_details":{"reason":"content_filter"},"output":[{"id":"fc_1","type":"function_call","call_id":"call_1","name":"get_weather","arguments":"{\"city\":\"Paris\"}"}],"usage":{"input_tokens":12,"output_tokens":8}}}|};
  match Acc.finalize_stream_acc acc with
  | Error _ -> Alcotest.fail "expected Ok response for incomplete terminal"
  | Ok response ->
    Alcotest.(check bool)
      "content_filter incomplete -> ContentFilter, not MaxTokens"
      true
      (response.stop_reason = ContentFilter);
    Alcotest.(check bool)
      "partial function_call dropped for non-token incomplete reason"
      false
      (List.exists
         (function
           | Llm_provider.Types.ToolUse _ -> true
           | _ -> false)
         response.content)
;;

let test_responses_stream_output_item_done_and_content_index_blocks () =
  let module Acc = Llm_provider.Complete_stream_acc in
  let state =
    S.create_openai_stream_state ~provider:"openai_compat" ~model:"gpt-5.5" ()
  in
  let acc = Acc.create_stream_acc () in
  let feed evt_type data =
    let events, _ = S.responses_sse_to_events state (Some evt_type) data in
    List.iter (Acc.accumulate_event acc) events;
    events
  in
  ignore
    (feed
       "response.created"
       {|{"type":"response.created","response":{"id":"resp_phase","model":"gpt-5.5","status":"in_progress"}}|});
  let delta0 =
    feed
      "response.output_text.delta"
      {|{"type":"response.output_text.delta","output_index":0,"content_index":0,"delta":"checking"}|}
  in
  let delta1 =
    feed
      "response.output_text.delta"
      {|{"type":"response.output_text.delta","output_index":1,"content_index":0,"delta":"one"}|}
  in
  let delta2 =
    feed
      "response.output_text.delta"
      {|{"type":"response.output_text.delta","output_index":1,"content_index":1,"delta":"two"}|}
  in
  (match delta0, delta1, delta2 with
   | ( [ ContentBlockStart { index = 0; content_type = "text"; _ }
       ; ContentBlockDelta { index = 0; delta = TextDelta "checking" }
       ]
     , [ ContentBlockStart { index = 1; content_type = "text"; _ }
       ; ContentBlockDelta { index = 1; delta = TextDelta "one" }
       ]
     , [ ContentBlockStart { index = 2; content_type = "text"; _ }
       ; ContentBlockDelta { index = 2; delta = TextDelta "two" }
       ] ) -> ()
   | _ -> Alcotest.fail "expected distinct text blocks per (output_index, content_index)");
  ignore
    (feed
       "response.output_item.done"
       {|{"type":"response.output_item.done","output_index":0,"item":{"id":"msg_0","type":"message","role":"assistant","phase":"commentary","content":[{"type":"output_text","text":"checking"}]}}|});
  ignore
    (feed
       "response.output_item.done"
       {|{"type":"response.output_item.done","output_index":1,"item":{"id":"msg_1","type":"message","role":"assistant","phase":"final_answer","content":[{"type":"output_text","text":"one"},{"type":"output_text","text":"two"}]}}|});
  let completed =
    feed
      "response.completed"
      {|{"type":"response.completed","response":{"id":"resp_phase","model":"gpt-5.5","status":"completed"}}|}
  in
  (match completed with
   | [ ResponsesOutputItems
         [ (Response_replay.Message Response_replay.Commentary, [ 0 ])
         ; (Response_replay.Message Response_replay.Final_answer, [ 1; 2 ])
         ]
     ; MessageDelta { stop_reason = Some EndTurn; _ }
     ; MessageStop
     ] -> ()
   | _ -> Alcotest.fail "expected output_item.done groups to be published on response.completed");
  match Acc.finalize_stream_acc acc with
  | Error _ -> Alcotest.fail "expected output_item.done stream to finalize"
  | Ok response ->
    Alcotest.(check bool)
      "multipart text content preserved"
      true
      (response.content = [ Text "checking"; Text "one"; Text "two" ]);
    let expected_replay =
      Some
        [ { Response_replay.kind = Response_replay.Message Response_replay.Commentary
          ; content_count = 1
          }
        ; { Response_replay.kind = Response_replay.Message Response_replay.Final_answer
          ; content_count = 2
          }
        ]
    in
    Alcotest.(check bool)
      "response_replay telemetry retained"
      true
      (Option.bind response.telemetry (fun t -> t.response_replay) = expected_replay)
;;

let test_responses_stream_incomplete_item_status_drops_function_call () =
  let module Acc = Llm_provider.Complete_stream_acc in
  let state =
    S.create_openai_stream_state ~provider:"openai_compat" ~model:"gpt-5.5" ()
  in
  let acc = Acc.create_stream_acc () in
  let feed evt_type data =
    let events, _ = S.responses_sse_to_events state (Some evt_type) data in
    List.iter (Acc.accumulate_event acc) events
  in
  feed
    "response.created"
    {|{"type":"response.created","response":{"id":"resp_inc_item","model":"gpt-5.5","status":"in_progress"}}|};
  feed
    "response.completed"
    {|{"type":"response.completed","response":{"id":"resp_inc_item","model":"gpt-5.5","status":"completed","output":[{"id":"msg_0","type":"message","role":"assistant","phase":"commentary","content":[{"type":"output_text","text":"partial"}]},{"id":"fc_inc","type":"function_call","status":"incomplete","call_id":"call_inc","name":"lookup","arguments":"{\"q\":"}]}}|};
  match Acc.finalize_stream_acc acc with
  | Error _ -> Alcotest.fail "expected incomplete function_call item to be dropped without failing stream"
  | Ok response ->
    Alcotest.(check bool)
      "only completed message survives"
      true
      (response.content = [ Text "partial" ])
;;

let test_responses_stream_conflicting_reasoning_and_phase_fail_closed () =
  let state_phase =
    S.create_openai_stream_state ~provider:"openai_compat" ~model:"gpt-5.5" ()
  in
  ignore
    (S.responses_sse_to_events
       state_phase
       (Some "response.output_item.done")
       {|{"type":"response.output_item.done","output_index":0,"item":{"id":"msg_0","type":"message","role":"assistant","phase":"commentary","content":[{"type":"output_text","text":"same"}]}}|});
  let phase_events, _ =
    S.responses_sse_to_events
      state_phase
      (Some "response.completed")
      {|{"type":"response.completed","response":{"id":"resp_1","model":"gpt-5.5","status":"completed","output":[{"id":"msg_0","type":"message","role":"assistant","phase":"final_answer","content":[{"type":"output_text","text":"same"}]}]}}|}
  in
  Alcotest.(check bool)
    "conflicting message phase emits SSEParseFailed"
    true
    (List.exists
       (function
         | SSEParseFailed { reason = "responses_replay:conflicting_item_kind_or_phase"; _ } ->
           true
         | _ -> false)
       phase_events);
  let state_reasoning =
    S.create_openai_stream_state ~provider:"openai_compat" ~model:"gpt-5.5" ()
  in
  ignore
    (S.responses_sse_to_events
       state_reasoning
       (Some "response.output_item.done")
       {|{"type":"response.output_item.done","output_index":0,"item":{"id":"rs_0","type":"reasoning","encrypted_content":"enc_a","summary":[]}}|});
  let reasoning_events, _ =
    S.responses_sse_to_events
      state_reasoning
      (Some "response.completed")
      {|{"type":"response.completed","response":{"id":"resp_2","model":"gpt-5.5","status":"completed","output":[{"id":"rs_0","type":"reasoning","encrypted_content":"enc_b","summary":[]}]}}|}
  in
  Alcotest.(check bool)
    "conflicting encrypted reasoning emits SSEParseFailed"
    true
    (List.exists
       (function
         | SSEParseFailed { reason = "responses_replay:conflicting_reasoning_item"; _ } ->
           true
         | _ -> false)
       reasoning_events)
;;

(* The three identity cases the replay guard must tell apart, pinned end to end
   through [responses_sse_to_events] in this file too: an echo that lost its
   id, a terminal array whose positions do not match the done frames'
   [output_index], and two different ids landing on one index. *)
let test_responses_stream_reasoning_identity_cases () =
  let module Acc = Llm_provider.Complete_stream_acc in
  let state () =
    S.create_openai_stream_state ~provider:"openai_compat" ~model:"gpt-5.5" ()
  in
  let feed state acc evt_type data =
    let events, _ = S.responses_sse_to_events state (Some evt_type) data in
    List.iter (Acc.accumulate_event acc) events
  in
  let done_reasoning index id ciphertext =
    Printf.sprintf
      {|{"type":"response.output_item.done","output_index":%d,"item":{"id":"%s","type":"reasoning","encrypted_content":"%s","summary":[]}}|}
      index id ciphertext
  in
  let has_redacted response =
    List.exists
      (function RedactedThinking _ -> true | _ -> false)
      response.Llm_provider.Types.content
  in
  (* (a) an echo without the id is unknown identity, not a ciphertext conflict *)
  (let state = state () and acc = Acc.create_stream_acc () in
   feed state acc "response.output_item.done" (done_reasoning 0 "rs_a" "enc_a");
   feed state acc "response.completed"
     {|{"type":"response.completed","response":{"id":"resp_a","model":"gpt-5.5","status":"completed","output":[{"type":"reasoning","encrypted_content":"enc_b","summary":[]}]}}|};
   match Acc.finalize_stream_acc acc with
   | Error _ -> Alcotest.fail "an id-less echo failed the turn"
   | Ok response ->
     Alcotest.(check bool) "id-less echo keeps the done item" true
       (has_redacted response));
  (* (b) the terminal array only orders items; positions must not collide *)
  (let state = state () and acc = Acc.create_stream_acc () in
   feed state acc "response.output_item.done" (done_reasoning 1 "rs_1" "enc_a");
   feed state acc "response.completed"
     {|{"type":"response.completed","response":{"id":"resp_b","model":"gpt-5.5","status":"completed","output":[{"id":"msg_0","type":"message","role":"assistant","phase":"commentary","content":[{"type":"output_text","text":"checking"}]},{"id":"rs_1","type":"reasoning","encrypted_content":"enc_a","summary":[]}]}}|};
   match Acc.finalize_stream_acc acc with
   | Error _ -> Alcotest.fail "a shifted terminal position collided with the reasoning index"
   | Ok response ->
     Alcotest.(check bool) "the shifted echo keeps both items" true
       (has_redacted response
        && List.exists (function Text "checking" -> true | _ -> false) response.content));
  (* (c) two different ids are two items: a refusal, with its own reason *)
  (let state = state () and acc = Acc.create_stream_acc () in
   feed state acc "response.output_item.done" (done_reasoning 0 "rs_a" "enc_a");
   feed state acc "response.completed"
     {|{"type":"response.completed","response":{"id":"resp_c","model":"gpt-5.5","status":"completed","output":[{"id":"rs_b","type":"reasoning","encrypted_content":"enc_b","summary":[]}]}}|};
   match Acc.finalize_stream_acc acc with
   | Error (Stream_parse_failed { reason; _ }) ->
     Alcotest.(check string) "another item's id is an identity conflict" reason
       "responses_replay:conflicting_output_item_identity"
   | Error _ -> Alcotest.fail "the identity conflict lost its reason"
   | Ok _ -> Alcotest.fail "an output index rebound to another identified item")
;;

let test_responses_stream_uncovered_content_fails_closed () =
  let module Acc = Llm_provider.Complete_stream_acc in
  let acc = Acc.create_stream_acc () in
  List.iter
    (Acc.accumulate_event acc)
    [ MessageStart { id = "resp_uncovered"; model = "gpt-5.5"; usage = None }
    ; ContentBlockStart
        { index = 0; content_type = "text"; tool_id = None; tool_name = None }
    ; ContentBlockDelta { index = 0; delta = TextDelta "covered" }
    ; ContentBlockStart
        { index = 1; content_type = "text"; tool_id = None; tool_name = None }
    ; ContentBlockDelta { index = 1; delta = TextDelta "uncovered" }
    ; ResponsesOutputItems
        [ (Response_replay.Message Response_replay.Final_answer, [ 0 ]) ]
    ; MessageDelta { stop_reason = Some EndTurn; usage = None }
    ; MessageStop
    ];
  match Acc.finalize_stream_acc acc with
  | Error (Stream_parse_failed { reason = "responses_replay:uncovered_content"; _ }) -> ()
  | Error _ | Ok _ ->
    Alcotest.fail "expected uncovered streamed block to fail closed with responses_replay:uncovered_content"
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

let parse_ollama_line_exn data =
  match OL.parse_ollama_ndjson_chunk data with
  | OL.Ollama_chunk chunk -> chunk
  | OL.Ollama_provider_error { message; error_type; _ } ->
    Alcotest.failf
      "expected Ollama NDJSON stream chunk, got provider error message=%S type=%s"
      message
      (Option.value ~default:"<none>" error_type)
  | OL.Ollama_parse_failed { reason; _ } ->
    Alcotest.failf
      "expected Ollama NDJSON stream chunk, got parse failure reason=%S"
      reason
;;

let test_ollama_native_interleaved_thinking_tool_text_finalizes () =
  let module Acc = Llm_provider.Complete_stream_acc in
  let state = S.create_openai_stream_state ~provider:"ollama" ~model:"qwen3.5:397b" () in
  let acc = Acc.create_stream_acc () in
  let feed line =
    let chunk = parse_ollama_line_exn line in
    let events, _ = S.ollama_chunk_to_events state chunk in
    List.iter (Acc.accumulate_event acc) events
  in
  feed
    {|{"model":"qwen3.5:397b","message":{"role":"assistant","thinking":"plan-"},"done":false}|};
  feed
    {|{"model":"qwen3.5:397b","message":{"role":"assistant","content":"visible"},"done":false}|};
  feed
    {|{"model":"qwen3.5:397b","message":{"role":"assistant","thinking":"done","tool_calls":[{"id":"call_1","function":{"name":"lookup","arguments":{"city":"Seoul"}}}]},"done":true,"done_reason":"tool_calls","prompt_eval_count":13,"eval_count":8}|};
  match Acc.finalize_stream_acc acc with
  | Error _ -> Alcotest.fail "expected finalized Ollama native stream"
  | Ok result ->
    Alcotest.(check bool) "stop reason" true (result.stop_reason = StopToolUse);
    (match result.usage with
     | Some usage ->
       Alcotest.(check int) "input tokens" 13 usage.input_tokens;
       Alcotest.(check int) "output tokens" 8 usage.output_tokens
     | None -> Alcotest.fail "expected done-line usage");
    (match result.content with
     | [ Thinking { content = "plan-done"; _ }
       ; Text "visible"
       ; ToolUse { id = "call_1"; name = "lookup"; input }
       ] ->
       Alcotest.(check bool) "tool args" true (input = `Assoc [ "city", `String "Seoul" ])
     | _ ->
       Alcotest.fail "expected thinking, visible text, and tool use to stay separated")
;;

let test_ollama_idless_tool_identity_matches_final_response () =
  let state = S.create_openai_stream_state ~provider:"ollama" ~model:"qwen" () in
  let chunk =
    parse_ollama_line_exn
      {|{"model":"qwen","message":{"role":"assistant","tool_calls":[{"function":{"name":"lookup","arguments":{"city":"Seoul"}}}]},"done":true,"done_reason":"tool_calls"}|}
  in
  let events, _ = S.ollama_chunk_to_events state chunk in
  let start_id =
    match events with
    | ContentBlockStart { content_type = "tool_use"; tool_id = Some id; _ } :: _ -> id
    | _ -> Alcotest.fail "expected Ollama id-less tool start to receive an identity"
  in
  let acc = Acc.create_stream_acc () in
  Acc.accumulate_event acc (MessageStart { id = "ollama"; model = "qwen"; usage = None });
  List.iter (Acc.accumulate_event acc) events;
  match Acc.finalize_stream_acc acc with
  | Ok { content = [ ToolUse { id; name = "lookup"; _ } ]; _ } ->
    Alcotest.(check string) "Ollama start and final identity" start_id id
  | Ok _ -> Alcotest.fail "expected one Ollama ToolUse"
  | Error _ -> Alcotest.fail "expected Ollama id-less tool stream to finalize"
;;

let test_ollama_idless_complete_calls_are_distinct_across_chunks () =
  let state = S.create_openai_stream_state ~provider:"ollama" ~model:"qwen" () in
  let acc = Acc.create_stream_acc () in
  Acc.accumulate_event acc (MessageStart { id = "ollama"; model = "qwen"; usage = None });
  let feed line =
    let chunk = parse_ollama_line_exn line in
    let events, _ = S.ollama_chunk_to_events state chunk in
    List.iter (Acc.accumulate_event acc) events
  in
  (* Both complete provider items occupy array index 0 in their own chunk.
     They are two call occurrences, not fragments of one call. *)
  feed
    {|{"model":"qwen","message":{"role":"assistant","tool_calls":[{"function":{"name":"lookup","arguments":{"city":"Seoul"}}}]},"done":false}|};
  feed
    {|{"model":"qwen","message":{"role":"assistant","tool_calls":[{"function":{"name":"lookup","arguments":{"city":"Seoul"}}}]},"done":true,"done_reason":"tool_calls"}|};
  match Acc.finalize_stream_acc acc with
  | Ok
      { content =
          [ ToolUse { id = first_id; name = "lookup"; input = first_input }
          ; ToolUse { id = second_id; name = "lookup"; input = second_input }
          ]
      ; _
      } ->
    Alcotest.(check bool) "occurrence ids differ" true (first_id <> second_id);
    Alcotest.(check bool)
      "first input"
      true
      (first_input = `Assoc [ "city", `String "Seoul" ]);
    Alcotest.(check bool)
      "second input"
      true
      (second_input = `Assoc [ "city", `String "Seoul" ])
  | Ok _ -> Alcotest.fail "expected two distinct id-less Ollama ToolUse occurrences"
  | Error _ -> Alcotest.fail "expected complete id-less occurrences to finalize"
;;

let test_rejected_chunk_preserves_inline_framing () =
  let check prefix rejected continuation =
    let state = S.create_openai_stream_state ~inline_reasoning:true () in
    let feed content tool terminal =
      let delta = ["content", `String content] @
        (match tool with
         | None -> []
         | Some id ->
             let fields = ["index", `Int 0; "function", `Assoc
               ["name", `String "fixture"; "arguments", `String ""]] @
               (match id with None -> [] | Some id -> ["id", `String id]) in
             ["tool_calls", `List [`Assoc fields]]) in
      let wire = `Assoc ["id", `String "fixture-response"; "model", `String "fixture";
        "choices", `List [`Assoc ["delta", `Assoc delta; "finish_reason",
          (if terminal then `String "stop" else `Null)]]] |> Yojson.Safe.to_string in
      fst
        (S.openai_sse_parse_result_to_events
           state
           (OW.parse_openai_sse_chunk
              ~streaming_reasoning:RD.No_streaming_reasoning
              wire))
    in
    let before = feed prefix (Some None) false in
    let invalid = feed rejected (Some (Some "late-provider-id")) false in
    Alcotest.(check bool) "rejected chunk exposes only a typed parse failure" true
      (match invalid with [SSEParseFailed _] -> true | _ -> false);
    let after = feed continuation None true in
    let payloads = List.filter_map (function
      | ContentBlockDelta {delta = TextDelta text; _} -> Some ("text", text)
      | ContentBlockDelta {delta = ThinkingDelta text; _} -> Some ("thinking", text)
      | _ -> None) (before @ after) in
    Alcotest.(check (list (pair string string))) "accepted bytes retain their channel"
      ["thinking", "private"; "text", "reply"] payloads
  in
  check "<thi" "nk>discarded</think>" "nk>private</think>reply";
  check "<think>private</thi" "nk>discarded" "nk>reply"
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

let test_responses_stream_failed_reads_nested_response_error () =
  let state =
    S.create_openai_stream_state ~provider:"openai_compat" ~model:"gpt-5.5" ()
  in
  let events, _ =
    S.responses_sse_to_events
      state
      (Some "response.failed")
      {|{"type":"response.failed","response":{"id":"resp_fail","status":"failed","error":{"code":"rate_limit_exceeded","message":"Rate limit reached for gpt-5.5"}}}|}
  in
  match events with
  | [ SSEError { message; error_type; _ } ] ->
    Alcotest.(check string)
      "nested response.failed error message"
      "Rate limit reached for gpt-5.5"
      message;
    Alcotest.(check (option string))
      "nested response.failed error code"
      (Some "rate_limit_exceeded")
      error_type
  | _ -> Alcotest.fail "expected SSEError with nested response.error"
;;

let test_ollama_stop_reason_tracks_prior_chunk_tool_blocks () =
  let state = S.create_openai_stream_state ~provider:"ollama" ~model:"qwen3" () in
  let tc : OL.ollama_tool_call_delta =
    { oll_tc_index = 0
    ; oll_tc_id = Some "call_1"
    ; oll_tc_name = Some "lookup"
    ; oll_tc_arguments = Some (OW.Args_complete {|{"q":"a"}|})
    }
  in
  let chunk1 : OL.ollama_chunk =
    { oll_model = "qwen3"
    ; oll_delta_content = None
    ; oll_delta_thinking = None
    ; oll_tool_calls = [ tc ]
    ; oll_is_done = false
    ; oll_done_reason = None
    ; oll_usage = None
    ; oll_timings = None
    }
  in
  let chunk2 : OL.ollama_chunk =
    { chunk1 with oll_tool_calls = []; oll_is_done = true; oll_done_reason = Some "stop" }
  in
  ignore (S.ollama_chunk_to_events state chunk1);
  let done_events, _ = S.ollama_chunk_to_events state chunk2 in
  let has_tool_use_stop =
    List.exists
      (function
        | MessageDelta { stop_reason = Some StopToolUse; _ } -> true
        | _ -> false)
      done_events
  in
  Alcotest.(check bool)
    "done chunk after prior-chunk tool call emits StopToolUse"
    true
    has_tool_use_stop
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


let () =
  let open Alcotest in
  run
    "streaming_openai"
    [ ( "parse_openai_sse_chunk"
      , [ test_case "text chunk" `Quick test_parse_text_chunk
        ; test_case "[DONE] sentinel" `Quick test_parse_done_sentinel
        ; test_case
            "sse cache_write, reasoning_tokens, and upstream_provider"
            `Quick
            test_parse_sse_chunk_cache_write_reasoning_and_upstream_provider
        ; test_case "finish_reason" `Quick test_parse_finish_reason
        ; test_case
            "final chunk llama-server timings"
            `Quick
            test_parse_final_chunk_llama_server_timings
        ; test_case
            "final chunk timings cache hit"
            `Quick
            test_parse_final_chunk_timings_cache_hit
        ; test_case
            "prompt_progress reports metadata without a token"
            `Quick
            test_parse_prompt_progress_chunk_reports_prelude
        ; test_case "tool_call start" `Quick test_parse_tool_call_start
        ; test_case "tool_call args" `Quick test_parse_tool_call_args
        ; test_case "usage" `Quick test_parse_usage
        ; test_case "gateway spend in both chunk shapes" `Quick
            test_parse_gateway_spend_in_both_chunk_shapes
        ; test_case "gateway spend reaches stream telemetry" `Quick
            test_gateway_spend_reaches_stream_telemetry
        ; test_case "gateway-only delta is kept across later deltas" `Quick
            test_gateway_only_delta_is_kept_across_later_deltas
        ; test_case "invalid JSON" `Quick test_parse_invalid_json
        ; test_case "empty choices" `Quick test_parse_empty_choices
        ; test_case "reasoning_content" `Quick test_parse_reasoning_chunk
        ; test_case
            "declared ollama reasoning member"
            `Quick
            test_parse_declared_ollama_reasoning_member
        ; test_case
            "undeclared reasoning member is typed"
            `Quick
            test_parse_undeclared_reasoning_member_is_typed
        ; test_case
            "blank declared member does not fall through"
            `Quick
            test_parse_blank_declared_member_does_not_fall_through
        ; test_case
            "either-member row reads both upstream spellings"
            `Quick
            test_parse_either_member_row_reads_both_upstream_spellings
        ; test_case
            "either-member declaration refuses typos"
            `Quick
            test_either_member_declaration_refuses_typos
        ; test_case
            "spacing slices stay in reasoning text"
            `Quick
            test_spacing_slices_stay_in_reasoning_text
        ; test_case
            "spacing slice stays in split reasoning details"
            `Quick
            test_spacing_slice_stays_in_split_reasoning_details
        ; test_case
            "reasoning dialect field"
            `Quick
            test_parse_reasoning_uses_dialect_delta_field
        ; test_case
            "no streaming reasoning dialect"
            `Quick
            test_parse_reasoning_respects_no_streaming_dialect
        ; test_case
            "minimax split reasoning details"
            `Quick
            test_parse_minimax_split_reasoning_details
        ; test_case
            "openrouter encrypted details without text"
            `Quick
            test_parse_openrouter_encrypted_details_without_text
        ; test_case
            "openrouter declared field and details"
            `Quick
            test_parse_openrouter_reads_declared_field_and_details
        ; test_case
            "plain delta field drops openrouter details"
            `Quick
            test_plain_delta_field_drops_openrouter_details
        ; test_case
            "minimax split malformed details"
            `Quick
            test_parse_minimax_split_malformed_details_fails_closed
        ; test_case
            "minimax split malformed detail item"
            `Quick
            test_parse_minimax_split_malformed_detail_item_fails_closed
        ] )
    ; ( "inline_transaction_rollback", [test_case "rejected chunk preserves framing" `Quick test_rejected_chunk_preserves_inline_framing] )
    ; ( "openai_chunk_to_events"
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
    ; ( "responses_sse_to_events"
      , [ test_case
            "non-object frame is a typed parse failure"
            `Quick
            test_responses_non_object_frame_is_parse_failure
        ; test_case "Responses prompt progress is scoped provider metadata" `Quick
            test_responses_prompt_progress
        ; test_case
            "responses sse cache_write and reasoning_tokens"
            `Quick
            test_responses_stream_cache_write_and_reasoning_tokens
        ; test_case
            "responses sse null input_tokens_details"
            `Quick
            test_responses_stream_null_input_tokens_details
        ; test_case
            "reasoning tool and terminal"
            `Quick
            test_responses_stream_reasoning_tool_and_terminal
        ; test_case
            "hidden reasoning before tool"
            `Quick
            test_responses_stream_hidden_reasoning_before_tool
        ; test_case
            "id-less start identity equals finalized ToolUse"
            `Quick
            test_responses_stream_idless_tool_identity_matches_final_response
        ; test_case
            "item id is not tool identity"
            `Quick
            test_responses_stream_item_id_is_not_tool_identity
        ; test_case
            "arguments delta preserves call id"
            `Quick
            test_responses_stream_arguments_delta_preserves_call_id
        ; test_case
            "interleaved reasoning/tool/text finalizes"
            `Quick
            test_responses_stream_interleaved_reasoning_tool_text_finalizes
        ; test_case
            "incomplete drops partial tool (#2073)"
            `Quick
            test_responses_stream_incomplete_drops_partial_tool
        ; test_case
            "incomplete content_filter drops tool (#2073)"
            `Quick
            test_responses_stream_incomplete_content_filter_drops_tool
        ; test_case
            "output_item.done and per-content_index text blocks"
            `Quick
            test_responses_stream_output_item_done_and_content_index_blocks
        ; test_case
            "incomplete item status drops function_call"
            `Quick
            test_responses_stream_incomplete_item_status_drops_function_call
        ; test_case
            "conflicting reasoning and phase fail closed"
            `Quick
            test_responses_stream_conflicting_reasoning_and_phase_fail_closed
        ; test_case
            "reasoning identity cases (id-less echo, shifted index, distinct ids)"
            `Quick
            test_responses_stream_reasoning_identity_cases
        ; test_case
            "uncovered content fails closed"
            `Quick
            test_responses_stream_uncovered_content_fails_closed
        ; test_case
            "response.failed reads nested response.error"
            `Quick
            test_responses_stream_failed_reads_nested_response_error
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
    ; ( "ollama_ndjson_to_events"
      , [ test_case
            "native interleaved thinking/tool/text finalizes"
            `Quick
            test_ollama_native_interleaved_thinking_tool_text_finalizes
        ; test_case
            "id-less start identity equals finalized ToolUse"
            `Quick
            test_ollama_idless_tool_identity_matches_final_response
        ; test_case
            "id-less complete calls stay distinct across chunks"
            `Quick
            test_ollama_idless_complete_calls_are_distinct_across_chunks
        ; test_case
            "done chunk stop_reason sees tool calls from earlier chunk"
            `Quick
            test_ollama_stop_reason_tracks_prior_chunk_tool_blocks
        ] )
    ; ( "mistral_chunk_list_stream"
      , [ test_case
            "chunk-list stream finalizes thinking then answer"
            `Quick
            test_mistral_chunk_list_stream_finalizes
        ] )
    ]
;;
