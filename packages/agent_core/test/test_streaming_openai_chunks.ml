open Llm_provider.Types
open Test_streaming_openai_fixture

module S = Llm_provider.Streaming

module OW = Llm_provider.Openai_wire
module RD = Llm_provider.Reasoning_dialect
module Acc = Llm_provider.Complete_stream_acc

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

let expect_reasoning_parse_failed ~streaming_reasoning label expected_reason data =
  let parsed = OW.parse_openai_sse_chunk ~streaming_reasoning data in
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

let expect_split_parse_failed =
  expect_reasoning_parse_failed
    ~streaming_reasoning:(RD.Delta_field_and_details "reasoning_content")
;;

(* However the row declares it, a declared member that is not text is refused
   by its name. *)
let test_parse_declared_member_that_is_not_text_is_refused () =
  List.iter
    (fun (label, streaming_reasoning) ->
       expect_reasoning_parse_failed
         ~streaming_reasoning
         label
         "malformed_delta_reasoning_field:reasoning_content:not_string"
         {|{"id":"c","model":"m","choices":[{"index":0,"delta":{"reasoning_content":["bad"],"reasoning":"text"},"finish_reason":null}]}|})
    [ "one member", RD.Delta_field "reasoning_content"
    ; ( "either member"
      , RD.Delta_field_either { replayed = "reasoning_content"; also_read = "reasoning" } )
    ; "member and details", RD.Delta_field_and_details "reasoning_content"
    ]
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

let suites =
  let open Alcotest in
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
            "declared member that is not text is refused by name"
            `Quick
            test_parse_declared_member_that_is_not_text_is_refused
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
  ; ( "inline_transaction_rollback"
    , [ test_case "rejected chunk preserves framing" `Quick test_rejected_chunk_preserves_inline_framing
      ] )
  ]
