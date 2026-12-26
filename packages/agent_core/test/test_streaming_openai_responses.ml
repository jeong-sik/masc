open Llm_provider.Types

module S = Llm_provider.Streaming
module OL = Llm_provider.Ollama_wire
module OW = Llm_provider.Openai_wire

module Acc = Llm_provider.Complete_stream_acc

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
        [ Replay_item (Response_replay.Reasoning, [ 0 ])
        ; Replay_item (Response_replay.Function_call, [ 1 ])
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
         [ Replay_item (Response_replay.Reasoning, [ 1 ])
         ; Replay_item (Response_replay.Function_call, [ 0 ])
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
         [ Replay_item (Response_replay.Message Response_replay.Commentary, [ 0 ])
         ; Replay_item (Response_replay.Message Response_replay.Final_answer, [ 1; 2 ])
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
      (response.content = [ Text "partial" ]);
    Alcotest.(check bool) "no call needs repair" true (response.unreadable_tool_uses = []);
    Alcotest.(check bool) "no request for a tool result" true (response.stop_reason = EndTurn)
;;

let test_responses_null_status_withdraws_the_open_block () =
  let state = S.create_openai_stream_state () in
  let acc = Acc.create_stream_acc () in
  let feed name data =
    let events, _ = S.responses_sse_to_events state (Some name) data in
    List.iter (Acc.accumulate_event acc) events;
    events
  in
  ignore (feed "response.created"
    {|{"type":"response.created","response":{"id":"r","model":"m","status":"in_progress"}}|});
  ignore (feed "response.output_item.added"
    {|{"type":"response.output_item.added","output_index":0,"item":{"id":"a","type":"function_call","call_id":"cut","name":"lookup"}}|});
  let terminal = feed "response.completed"
    {|{"type":"response.completed","response":{"id":"r","model":"m","status":"completed","output":[
      {"type":"function_call","id":"a","call_id":"cut","name":"lookup","status":null,"arguments":"{}"},
      {"type":"function_call","id":"b","call_id":"kept","name":"lookup","arguments":"{}"}
    ]}}|} in
  Alcotest.(check bool) "the preview receives the withdrawn block index" true
    (List.mem (ResponsesOutputItems
      [ Incomplete_function_call 0; Replay_item (Response_replay.Function_call, [ 1 ]) ]) terminal);
  match Acc.finalize_stream_acc acc with
  | Error _ -> Alcotest.fail "an unfinished item dropped its completed sibling"
  | Ok response ->
    Alcotest.(check bool) "only the omitted status admits the call" true
      (response.content = [ ToolUse { id = "kept"; name = "lookup"; input = `Assoc [] } ]
       && response.unreadable_tool_uses = [] && response.stop_reason = StopToolUse)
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

let test_incomplete_call_block_identity () =
  let tool index id =
    ContentBlockStart
      { index; content_type = "tool_use"; tool_id = Some id; tool_name = Some "lookup" }
  in
  let finish items =
    let acc = Acc.create_stream_acc () in
    List.iter
      (Acc.accumulate_event acc)
      [ MessageStart { id = "resp"; model = "gpt-5.5"; usage = None }
      ; ContentBlockStart
          { index = 0; content_type = "text"; tool_id = None; tool_name = None }
      ; ContentBlockDelta { index = 0; delta = TextDelta "checking" }
      ; tool 1 "cut"
      ; tool 2 "broken"
      ; ContentBlockDelta { index = 2; delta = InputJsonDelta "{" }
      ; ResponsesOutputItems items
      ; MessageDelta { stop_reason = Some StopToolUse; usage = None }
      ; MessageStop
      ];
    Acc.finalize_stream_acc acc
  in
  let message = Replay_item (Response_replay.Message Commentary, [ 0 ]) in
  let cut = Incomplete_function_call 1 in
  let broken = Replay_item (Response_replay.Function_call, [ 2 ]) in
  (match finish [ message; cut; broken ] with
   | Ok { content = [ Text "checking" ]
        ; unreadable_tool_uses = [ { tool_use_id = "broken"; tool_use_ordinal = 0; _ } ]
        ; stop_reason = StopToolUse
        ; _ } -> ()
   | Ok _ | Error _ -> Alcotest.fail "an unfinished call must not occupy a tool ordinal");
  let invalid items =
    match finish items with
    | Error (Stream_parse_failed { reason = "responses_replay:invalid_block_identity"; _ }) -> ()
    | Ok _ | Error _ -> Alcotest.fail "only a single existing call may be withdrawn"
  in
  invalid [ Incomplete_function_call 0; cut; broken ];
  invalid [ message; cut; broken; Incomplete_function_call 9 ];
  invalid [ message; cut; Replay_item (Response_replay.Function_call, [ 1 ]); broken ];
  (match finish [ message; cut ] with
   | Error (Stream_parse_failed { reason = "responses_replay:uncovered_content"; _ }) -> ()
   | Ok _ | Error _ -> Alcotest.fail "an unreadable call still needs an output item")
;;

let test_responses_unreadable_call_order () =
  let tool index id =
    ContentBlockStart
      { index; content_type = "tool_use"; tool_id = Some id; tool_name = Some "lookup" }
  in
  let call index = Replay_item (Response_replay.Function_call, [ index ]) in
  let acc = Acc.create_stream_acc () in
  List.iter
    (Acc.accumulate_event acc)
    [ MessageStart { id = "resp"; model = "gpt-5.5"; usage = None }
    ; tool 0 "cut"
    ; tool 1 "last"
    ; ContentBlockDelta { index = 1; delta = InputJsonDelta "{" }
    ; tool 2 "first"
    ; tool 3 "middle"
    ; ContentBlockDelta { index = 3; delta = InputJsonDelta "[" }
    ; ResponsesOutputItems [ Incomplete_function_call 0; call 2; call 3; call 1 ]
    ; MessageDelta { stop_reason = Some StopToolUse; usage = None }
    ; MessageStop
    ];
  match Acc.finalize_stream_acc acc with
  | Ok { content = [ ToolUse { id = "first"; _ } ]; unreadable_tool_uses; _ } ->
    Alcotest.(check (list (pair string int)))
      "repairs follow the finished calls, including readable siblings"
      [ "middle", 1; "last", 2 ]
      (List.map (fun call -> call.tool_use_id, call.tool_use_ordinal) unreadable_tool_uses)
  | Ok _ | Error _ -> Alcotest.fail "a reordered stream lost the readable call"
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
        [ Replay_item (Response_replay.Message Response_replay.Final_answer, [ 0 ]) ]
    ; MessageDelta { stop_reason = Some EndTurn; usage = None }
    ; MessageStop
    ];
  match Acc.finalize_stream_acc acc with
  | Error (Stream_parse_failed { reason = "responses_replay:uncovered_content"; _ }) -> ()
  | Error _ | Ok _ ->
    Alcotest.fail "expected uncovered streamed block to fail closed with responses_replay:uncovered_content"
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

let suites =
  let open Alcotest in
  [ ( "responses_sse_to_events"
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
            "null item status withdraws the open call without dropping its sibling"
            `Quick
            test_responses_null_status_withdraws_the_open_block
      ; test_case
            "conflicting reasoning and phase fail closed"
            `Quick
            test_responses_stream_conflicting_reasoning_and_phase_fail_closed
      ; test_case
            "reasoning identity cases (id-less echo, shifted index, distinct ids)"
            `Quick
            test_responses_stream_reasoning_identity_cases
      ; test_case "an incomplete item can only withdraw its own tool block"
          `Quick test_incomplete_call_block_identity
      ; test_case "argument failures follow the output order after an unfinished call"
          `Quick test_responses_unreadable_call_order
      ; test_case
            "uncovered content fails closed"
            `Quick
            test_responses_stream_uncovered_content_fails_closed
      ; test_case
            "response.failed reads nested response.error"
            `Quick
            test_responses_stream_failed_reads_nested_response_error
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
  ]
