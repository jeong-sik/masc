(** Unit tests for SSE streaming types and usage tracking. *)

open Agent_core.Types

(* Helper: create api_usage from input/output token counts *)
let make_usage inp out =
  { input_tokens = inp
  ; output_tokens = out
  ; cache_creation_input_tokens = 0
  ; cache_read_input_tokens = 0
  ; cost_usd = None
  }
;;

(* ------------------------------------------------------------------ *)
(* Usage tracking                                                       *)
(* ------------------------------------------------------------------ *)

let test_empty_usage () =
  Alcotest.(check int) "total_input_tokens is 0" 0 empty_usage.total_input_tokens;
  Alcotest.(check int) "total_output_tokens is 0" 0 empty_usage.total_output_tokens;
  Alcotest.(check int) "api_calls is 0" 0 empty_usage.api_calls
;;

let test_add_usage_basic () =
  let s = add_usage empty_usage (make_usage 100 50) in
  Alcotest.(check int) "input_tokens accumulated" 100 s.total_input_tokens;
  Alcotest.(check int) "output_tokens accumulated" 50 s.total_output_tokens;
  Alcotest.(check int) "api_calls incremented" 1 s.api_calls
;;

let test_add_usage_multiple () =
  let s0 = add_usage empty_usage (make_usage 100 50) in
  let s1 = add_usage s0 (make_usage 200 80) in
  Alcotest.(check int) "input_tokens summed" 300 s1.total_input_tokens;
  Alcotest.(check int) "output_tokens summed" 130 s1.total_output_tokens;
  Alcotest.(check int) "api_calls counted" 2 s1.api_calls
;;

let test_add_usage_zero_tokens () =
  let s = add_usage empty_usage (make_usage 0 0) in
  Alcotest.(check int) "zero input accepted" 0 s.total_input_tokens;
  Alcotest.(check int) "zero output accepted" 0 s.total_output_tokens;
  Alcotest.(check int) "api_calls still incremented" 1 s.api_calls
;;

let test_add_usage_immutable () =
  let s0 = add_usage empty_usage (make_usage 100 50) in
  let _s1 = add_usage s0 (make_usage 10 5) in
  (* s0 must not be mutated *)
  Alcotest.(check int) "original input_tokens unchanged" 100 s0.total_input_tokens;
  Alcotest.(check int) "original api_calls unchanged" 1 s0.api_calls
;;

(* ------------------------------------------------------------------ *)
(* SSE event type construction                                          *)
(* ------------------------------------------------------------------ *)

let test_sse_message_start () =
  let evt =
    MessageStart
      { id = "msg_abc"
      ; model = "claude-sonnet-4"
      ; usage =
          Some
            { input_tokens = 100
            ; output_tokens = 0
            ; cache_creation_input_tokens = 0
            ; cache_read_input_tokens = 0
            ; cost_usd = None
            }
      }
  in
  match evt with
  | MessageStart { id; model; usage = Some u } ->
    Alcotest.(check string) "id" "msg_abc" id;
    Alcotest.(check string) "model" "claude-sonnet-4" model;
    Alcotest.(check int) "input_tokens" 100 u.input_tokens
  | _ -> Alcotest.fail "expected MessageStart"
;;

let test_sse_content_block_delta_text () =
  let delta = TextDelta "hello" in
  let evt = ContentBlockDelta { index = 0; delta } in
  match evt with
  | ContentBlockDelta { index; delta = TextDelta s } ->
    Alcotest.(check int) "index" 0 index;
    Alcotest.(check string) "text" "hello" s
  | _ -> Alcotest.fail "expected ContentBlockDelta with TextDelta"
;;

let test_sse_message_stop () =
  match MessageStop with
  | MessageStop -> ()
  | _ -> Alcotest.fail "expected MessageStop"
;;

let test_sse_ping () =
  match Ping with
  | Ping -> ()
  | _ -> Alcotest.fail "expected Ping"
;;

let test_sse_error () =
  let evt =
    SSEError
      { message = "overloaded"
      ; error_type = None
      ; provider_status = None
      ; report = Provider_stated
      ; raw = "overloaded"
      }
  in
  match evt with
  | SSEError { message; _ } ->
    Alcotest.(check string) "error message" "overloaded" message
  | _ -> Alcotest.fail "expected SSEError"
;;

(* ------------------------------------------------------------------ *)
(* parse_sse_event                                                      *)
(* ------------------------------------------------------------------ *)

let test_parse_message_start () =
  let data =
    {|{"type":"message_start","message":{"id":"msg_01","model":"claude-3-7-sonnet-20250219","usage":{"input_tokens":42}}}|}
  in
  match Agent_core.Llm_provider.Streaming.parse_sse_event None data with
  | Some (MessageStart { id; model; usage }) ->
    Alcotest.(check string) "id" "msg_01" id;
    Alcotest.(check string) "model" "claude-3-7-sonnet-20250219" model;
    (match usage with
     | Some u -> Alcotest.(check int) "input_tokens" 42 u.input_tokens
     | None -> Alcotest.fail "expected Some usage")
  | Some _ -> Alcotest.fail "unexpected event type"
  | None -> Alcotest.fail "parse returned None"
;;

let test_parse_content_block_start () =
  let data =
    {|{"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}|}
  in
  match Agent_core.Llm_provider.Streaming.parse_sse_event None data with
  | Some (ContentBlockStart { index; content_type; _ }) ->
    Alcotest.(check int) "index" 0 index;
    Alcotest.(check string) "content_type" "text" content_type
  | Some _ -> Alcotest.fail "unexpected event type"
  | None -> Alcotest.fail "parse returned None"
;;

let test_parse_content_block_delta_text () =
  let data =
    {|{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"hello"}}|}
  in
  match Agent_core.Llm_provider.Streaming.parse_sse_event None data with
  | Some (ContentBlockDelta { index; delta = TextDelta s }) ->
    Alcotest.(check int) "index" 0 index;
    Alcotest.(check string) "text" "hello" s
  | Some _ -> Alcotest.fail "unexpected event type"
  | None -> Alcotest.fail "parse returned None"
;;

let test_parse_content_block_delta_thinking () =
  let data =
    {|{"type":"content_block_delta","index":1,"delta":{"type":"thinking_delta","thinking":"I think..."}}|}
  in
  match Agent_core.Llm_provider.Streaming.parse_sse_event None data with
  | Some (ContentBlockDelta { index = 1; delta = ThinkingDelta s }) ->
    Alcotest.(check string) "thinking" "I think..." s
  | Some _ -> Alcotest.fail "unexpected event type"
  | None -> Alcotest.fail "parse returned None"
;;

let test_parse_content_block_delta_signature () =
  let data =
    {|{"type":"content_block_delta","index":1,"delta":{"type":"signature_delta","signature":"sig_opaque"}}|}
  in
  match Agent_core.Llm_provider.Streaming.parse_sse_event None data with
  | Some (ContentBlockDelta { index = 1; delta = ThinkingSignatureDelta s }) ->
    Alcotest.(check string) "signature" "sig_opaque" s
  | Some _ -> Alcotest.fail "unexpected event type"
  | None -> Alcotest.fail "parse returned None"
;;

let test_parse_redacted_thinking_block_start () =
  let data =
    {|{"type":"content_block_start","index":0,"content_block":{"type":"redacted_thinking","data":"opaque_data"}}|}
  in
  match Agent_core.Llm_provider.Streaming.parse_sse_event None data with
  | Some (ContentBlockStart { index = 0; content_type; tool_id = Some data; _ }) ->
    Alcotest.(check string) "content_type" "redacted_thinking" content_type;
    Alcotest.(check string) "data carrier" "opaque_data" data
  | Some _ -> Alcotest.fail "unexpected event type"
  | None -> Alcotest.fail "parse returned None"
;;

let test_parse_content_block_delta_input_json () =
  let data =
    {|{"type":"content_block_delta","index":2,"delta":{"type":"input_json_delta","partial_json":"{\"k\":"}}|}
  in
  match Agent_core.Llm_provider.Streaming.parse_sse_event None data with
  | Some (ContentBlockDelta { index = 2; delta = InputJsonDelta s }) ->
    Alcotest.(check string) "partial_json" {|{"k":|} s
  | Some _ -> Alcotest.fail "unexpected event type"
  | None -> Alcotest.fail "parse returned None"
;;

let test_parse_content_block_delta_unknown_fails_closed () =
  let data =
    {|{"type":"content_block_delta","index":2,"delta":{"type":"future_delta","value":"do not drop"}}|}
  in
  match Agent_core.Llm_provider.Streaming.parse_sse_event None data with
  | Some (SSEParseFailed { raw; reason }) ->
    Alcotest.(check string) "raw preserved" data raw;
    Alcotest.(check bool)
      "reason names unsupported delta"
      true
      (String.starts_with
         ~prefix:"type_error: unsupported content_block_delta type: future_delta"
         reason)
  | Some _ -> Alcotest.fail "expected SSEParseFailed for unknown delta subtype"
  | None -> Alcotest.fail "parse returned None"
;;

let test_parse_content_block_stop () =
  let data = {|{"type":"content_block_stop","index":0}|} in
  match Agent_core.Llm_provider.Streaming.parse_sse_event None data with
  | Some (ContentBlockStop { index }) -> Alcotest.(check int) "index" 0 index
  | Some _ -> Alcotest.fail "unexpected event type"
  | None -> Alcotest.fail "parse returned None"
;;

let test_parse_message_delta_end_turn () =
  let data =
    {|{"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":57}}|}
  in
  match Agent_core.Llm_provider.Streaming.parse_sse_event None data with
  | Some (MessageDelta { stop_reason; usage }) ->
    (match stop_reason with
     | Some EndTurn -> ()
     | _ -> Alcotest.fail "expected EndTurn stop_reason");
    (match usage with
     | Some u -> Alcotest.(check (option int)) "output_tokens" (Some 57) u.output_tokens
     | None -> Alcotest.fail "expected Some usage")
  | Some _ -> Alcotest.fail "unexpected event type"
  | None -> Alcotest.fail "parse returned None"
;;

let test_parse_message_stop () =
  let data = {|{"type":"message_stop"}|} in
  match Agent_core.Llm_provider.Streaming.parse_sse_event None data with
  | Some MessageStop -> ()
  | Some _ -> Alcotest.fail "unexpected event type"
  | None -> Alcotest.fail "parse returned None"
;;

let test_parse_ping () =
  let data = {|{"type":"ping"}|} in
  match Agent_core.Llm_provider.Streaming.parse_sse_event None data with
  | Some Ping -> ()
  | Some _ -> Alcotest.fail "unexpected event type"
  | None -> Alcotest.fail "parse returned None"
;;

let test_parse_error_event () =
  let data =
    {|{"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}|}
  in
  match Agent_core.Llm_provider.Streaming.parse_sse_event None data with
  | Some (SSEError { message; error_type; _ }) ->
    Alcotest.(check string) "error message" "Overloaded" message;
    Alcotest.(check (option string)) "error type" (Some "overloaded_error") error_type
  | Some _ -> Alcotest.fail "unexpected event type"
  | None -> Alcotest.fail "parse returned None"
;;

(* A mid-stream error chunk: the provider failed after the 200 went out, so the
   chunk carries the error at the top level beside a choice that finished with
   "error". The shape is the "Mid-Stream Errors" example of OpenRouter's
   streaming reference (api_reference/streaming), whose code is the string
   "server_error". The numeric code follows OpenRouter's errors reference
   (api_reference/errors-and-debugging), which types a mid-stream error.code as
   the HTTP status number (e.g. 429, 502). *)
let openrouter_mid_stream_error ~code =
  Printf.sprintf
    {|{"id":"cmpl-abc123","object":"chat.completion.chunk","created":1234567890,"model":"openai/gpt-4o","provider":"openai","error":{"code":%s,"message":"Provider disconnected unexpectedly"},"choices":[{"index":0,"delta":{"content":""},"finish_reason":"error"}]}|}
    code
;;

let parse_openai data =
  Agent_core.Llm_provider.Openai_wire.parse_openai_sse_chunk
    ~streaming_reasoning:Agent_core.Llm_provider.Reasoning_dialect.No_streaming_reasoning
    data
;;

let test_missing_provider_message_does_not_promote_raw () =
  let module Backend = Agent_core.Llm_provider.Backend_openai_parse in
  let expected_message = "Unknown API error" in
  let private_detail = "opaque-exact-secret-sentinel/" ^ String.make (64 * 1024) 'x' in
  let check_diagnostic message error_type provider_status report =
    Alcotest.(check string) "message is independent of raw payload"
      expected_message message;
    Alcotest.(check (option string)) "provider discriminator is preserved"
      (Some "provider_owned_kind") error_type;
    Alcotest.(check (option int)) "provider condition is preserved"
      (Some 429) (Option.map (fun (s : provider_status) -> s.status) provider_status);
    Alcotest.(check bool) "provider still owns the failure" true
      (report = Provider_stated)
  in
  List.iter
    (fun (message_fields, generic_should_parse) ->
       let error = `Assoc
         ([ "type", `String "provider_owned_kind"; "code", `Int 429
          ; "private_detail", `String private_detail ] @ message_fields) in
       let choice = `Assoc
         [ "index", `Int 0; "finish_reason", `String "error"; "error", error ] in
       List.iter
         (fun json ->
            let raw = Yojson.Safe.to_string json in
            (match parse_openai raw with
             | Agent_core.Llm_provider.Openai_wire.Openai_provider_error
                 { message; error_type; provider_status; report; raw = evidence } ->
               check_diagnostic message error_type provider_status report;
               Alcotest.(check string) "raw evidence remains separate and exact" raw evidence
             | _ -> Alcotest.fail "missing message lost its typed provider failure");
            match Backend.parse_openai_response_result_json json with
            | Error (Backend.Provider_error { message; error_type; provider_status; report }) ->
              check_diagnostic message error_type provider_status report
            | _ -> Alcotest.fail "non-streaming response disagrees with streaming error")
         [ `Assoc [ "error", error ]; `Assoc [ "choices", `List [ choice ] ] ];
       let raw = Yojson.Safe.to_string (`Assoc [ "type", `String "error"; "error", error ]) in
       match Agent_core.Llm_provider.Streaming.parse_sse_event None raw with
       | Some (SSEError { message; error_type; raw = evidence; _ }) when generic_should_parse ->
         Alcotest.(check string) "generic SSE uses a payload-independent message"
           expected_message message;
         Alcotest.(check (option string)) "generic SSE keeps provider type"
           (Some "provider_owned_kind") error_type;
         Alcotest.(check string) "generic SSE keeps separate raw evidence" raw evidence
       | Some (SSEParseFailed _) when not generic_should_parse -> ()
       | _ -> Alcotest.fail "generic SSE lost the error event")
    [ [], true; [ "message", `Null ], true; [ "message", `Int 7 ], false ]
;;

let require_provider_error label = function
  | Agent_core.Llm_provider.Openai_wire.Openai_provider_error { message; provider_status; _ }
    -> message, provider_status
  | Agent_core.Llm_provider.Openai_wire.Openai_chunk _ ->
    Alcotest.failf "%s: read as a chunk, whose finish_reason becomes a stop reason" label
  | Agent_core.Llm_provider.Openai_wire.Openai_done
  | Agent_core.Llm_provider.Openai_wire.Openai_empty
  | Agent_core.Llm_provider.Openai_wire.Openai_parse_failed _
  | Agent_core.Llm_provider.Openai_wire.Openai_undeclared_reasoning_member _ ->
    Alcotest.failf "%s: expected a provider error" label
;;

let declared_status (provider_status : provider_status option) =
  Option.map (fun (declared : provider_status) -> declared.status) provider_status
;;

let test_openai_mid_stream_error_declares_status () =
  let message, provider_status =
    require_provider_error "numeric code" (parse_openai (openrouter_mid_stream_error ~code:"502"))
  in
  Alcotest.(check string) "message" "Provider disconnected unexpectedly" message;
  Alcotest.(check (option int)) "declared status" (Some 502) (declared_status provider_status);
  Alcotest.(check (option string))
    "the body is the error object alone, not the chunk"
    (Some {|{"error":{"code":502,"message":"Provider disconnected unexpectedly"}}|})
    (Option.map (fun (declared : provider_status) -> declared.error_body) provider_status);
  let _, provider_status =
    require_provider_error
      "string code"
      (parse_openai (openrouter_mid_stream_error ~code:{|"server_error"|}))
  in
  Alcotest.(check (option int))
    "a string code declares no status"
    None
    (declared_status provider_status);
  let _, provider_status =
    require_provider_error "4xx code" (parse_openai (openrouter_mid_stream_error ~code:"400"))
  in
  Alcotest.(check (option int))
    "a 4xx after the 200 is not a provider condition"
    None
    (declared_status provider_status)
;;

let test_openai_error_finish_without_error_object () =
  let _, provider_status =
    require_provider_error
      "bare error finish"
      (parse_openai
         {|{"id":"c","model":"deepseek/deepseek-v4.1-flash","choices":[{"index":0,"delta":{"content":""},"finish_reason":"error"}]}|})
  in
  Alcotest.(check (option int)) "no status to read" None (declared_status provider_status)
;;

let test_openai_error_finish_with_choice_error () =
  let message, provider_status =
    require_provider_error
      "choice error"
      (parse_openai
         {|{"id":"c","model":"m","choices":[{"index":0,"delta":{"content":"partial"},"finish_reason":"error","error":{"code":429,"message":"slow down"}}]}|})
  in
  Alcotest.(check string) "message" "slow down" message;
  Alcotest.(check (option int)) "declared status" (Some 429) (declared_status provider_status);
  Alcotest.(check (option string))
    "the body is the choice's error object alone"
    (Some {|{"error":{"code":429,"message":"slow down"}}|})
    (Option.map (fun (declared : provider_status) -> declared.error_body) provider_status)
;;

let test_openai_normal_finish_stays_a_chunk () =
  match parse_openai {|{"id":"c","model":"m","choices":[{"index":0,"delta":{"content":"hi"},"finish_reason":"stop"}]}|} with
  | Agent_core.Llm_provider.Openai_wire.Openai_chunk chunk ->
    Alcotest.(check (option string))
      "finish reason"
      (Some "stop")
      chunk.Agent_core.Llm_provider.Openai_wire.finish_reason
  | Agent_core.Llm_provider.Openai_wire.Openai_done
  | Agent_core.Llm_provider.Openai_wire.Openai_empty
  | Agent_core.Llm_provider.Openai_wire.Openai_provider_error _
  | Agent_core.Llm_provider.Openai_wire.Openai_parse_failed _
  | Agent_core.Llm_provider.Openai_wire.Openai_undeclared_reasoning_member _ ->
    Alcotest.fail "a stop finish must stay a chunk"
;;

let test_parse_invalid_payloads () =
  let check_failure (event_type, payload, expected_reason) =
    match Agent_core.Llm_provider.Streaming.parse_sse_event event_type payload with
    | Some (SSEParseFailed { raw; reason }) ->
      Alcotest.(check string) "raw frame" payload raw;
      (match expected_reason with
       | Some expected -> Alcotest.(check string) "reason" expected reason
       | None -> Alcotest.(check bool) "JSON decoder supplied a reason" true (reason <> ""))
    | Some _ | None -> Alcotest.failf "invalid frame was not reported: %s" payload
  in
  List.iter check_failure
    [ None, "not json at all", None
    ; None, {|{"id":"foo"}|}, Some "sse_event_type_missing"
    ; Some "  ", "{}", Some "sse_event_type_blank"
    ; None, {|{"type":42}|}, Some "sse_event_type_not_string"
    ; Some "ping", "[]", Some "sse_payload_must_be_object"
    ]
;;

let test_parse_unknown_event_type () =
  let data = {|{"type":"unknown_future_event","data":"x"}|} in
  match Agent_core.Llm_provider.Streaming.parse_sse_event None data with
  | Some (SSEUnknownEventType { event_type; raw }) ->
    Alcotest.(check string) "event_type" "unknown_future_event" event_type;
    Alcotest.(check string) "raw" data raw
  | Some _ -> Alcotest.fail "expected SSEUnknownEventType"
  | None -> Alcotest.fail "parse returned None"
;;

let test_parse_message_start_with_cache () =
  let data =
    {|{"type":"message_start","message":{"id":"msg_cache","model":"claude-sonnet-4","usage":{"input_tokens":100,"cache_creation_input_tokens":50,"cache_read_input_tokens":30}}}|}
  in
  match Agent_core.Llm_provider.Streaming.parse_sse_event None data with
  | Some (MessageStart { id; usage; _ }) ->
    Alcotest.(check string) "id" "msg_cache" id;
    (match usage with
     | Some u ->
       (* Inclusive prompt total: exclusive wire 100 + creation 50 + read 30. *)
       Alcotest.(check int) "input_tokens" 180 u.input_tokens;
       Alcotest.(check int) "cache_creation" 50 u.cache_creation_input_tokens;
       Alcotest.(check int) "cache_read" 30 u.cache_read_input_tokens
     | None -> Alcotest.fail "expected Some usage")
  | Some _ -> Alcotest.fail "unexpected event type"
  | None -> Alcotest.fail "parse returned None"
;;

let test_message_delta_with_cache_usage () =
  (* message_delta may carry usage with cache metrics *)
  let data =
    {|{"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"input_tokens":0,"output_tokens":150,"cache_creation_input_tokens":0,"cache_read_input_tokens":0}}|}
  in
  match Agent_core.Llm_provider.Streaming.parse_sse_event None data with
  | Some (MessageDelta { stop_reason; usage }) ->
    (match stop_reason with
     | Some EndTurn -> ()
     | _ -> Alcotest.fail "expected end_turn");
    (match usage with
     | Some u ->
       Alcotest.(check (option int)) "output" (Some 150) u.output_tokens;
       Alcotest.(check (option int))
         "cache_write reported zero"
         (Some 0)
         u.cache_creation_input_tokens
     | None -> Alcotest.fail "expected usage in delta")
  | Some _ -> Alcotest.fail "unexpected event type"
  | None -> Alcotest.fail "parse returned None"
;;

let test_message_start_missing_output_tokens () =
  (* Some API responses may omit output_tokens in message_start usage *)
  let data =
    {|{"type":"message_start","message":{"id":"msg_partial","model":"claude-sonnet-5","usage":{"input_tokens":500}}}|}
  in
  match Agent_core.Llm_provider.Streaming.parse_sse_event None data with
  | Some (MessageStart { id; usage; _ }) ->
    Alcotest.(check string) "id" "msg_partial" id;
    (match usage with
     | Some u -> Alcotest.(check int) "input" 500 u.input_tokens
     | None -> Alcotest.fail "expected usage")
  | Some _ -> Alcotest.fail "unexpected event type"
  | None -> Alcotest.fail "parse returned None"
;;

let test_parse_with_explicit_event_type () =
  (* event_type parameter overrides the 'type' field in JSON *)
  let data =
    {|{"message":{"id":"msg_02","model":"claude-opus-5-5-20260101","usage":{"input_tokens":10}}}|}
  in
  match Agent_core.Llm_provider.Streaming.parse_sse_event (Some "message_start") data with
  | Some (MessageStart { id; _ }) ->
    Alcotest.(check string) "id via explicit event type" "msg_02" id
  | Some _ -> Alcotest.fail "unexpected event type"
  | None -> Alcotest.fail "parse returned None"
;;

(* ollama.com /v1 spells readable reasoning [reasoning] (config/runtime.toml
   measurement 2026-08-25), which is what the qwen3.5:397b fixture below
   declares and sends. *)
let parse_openai_chunk_exn data =
  match
    Agent_core.Llm_provider.Openai_wire.parse_openai_sse_chunk
      ~streaming_reasoning:(Agent_core.Llm_provider.Reasoning_dialect.Delta_field "reasoning")
      data
  with
  | Agent_core.Llm_provider.Openai_wire.Openai_chunk chunk -> chunk
  | Agent_core.Llm_provider.Openai_wire.Openai_done
  | Agent_core.Llm_provider.Openai_wire.Openai_empty
  | Agent_core.Llm_provider.Openai_wire.Openai_provider_error _
  | Agent_core.Llm_provider.Openai_wire.Openai_parse_failed _
  | Agent_core.Llm_provider.Openai_wire.Openai_undeclared_reasoning_member _ ->
    Alcotest.fail "expected OpenAI-compatible stream chunk"
;;

let test_openai_compat_interleaved_reasoning_and_tool_deltas () =
  (* Qwen/DeepSeek/Kimi/MiniMax/Nemotron-style OpenAI-compatible streams can
     interleave reasoning side-channel deltas with incremental tool-call
     argument JSON. They must become separate content blocks, not one visible
     assistant text buffer and not one shared argument buffer. *)
  let state =
    Agent_core.Llm_provider.Streaming.create_openai_stream_state
      ~provider:"ollama_cloud"
      ~model:"qwen3.5:397b"
      ()
  in
  let first =
    parse_openai_chunk_exn
      {|{"id":"chatcmpl-1","model":"qwen3.5:397b","choices":[{"delta":{"reasoning":"plan-","tool_calls":[{"index":0,"id":"call_1","type":"function","function":{"name":"lookup","arguments":"{\"city\":"}}]},"finish_reason":null}]}|}
  in
  let first_events, first_telemetry =
    Agent_core.Llm_provider.Streaming.openai_chunk_to_events state first
  in
  Alcotest.(check bool) "no first telemetry" true (Option.is_none first_telemetry);
  (match first_events with
   | [ MessageStart {id="chatcmpl-1";model="qwen3.5:397b";usage=None}
     ; ContentBlockStart { index = 0; content_type = "thinking"; _ }
     ; ContentBlockDelta { index = 0; delta = ThinkingDelta "plan-" }
     ; ContentBlockStart
         { index = 1
         ; content_type = "tool_use"
         ; tool_id = Some "call_1"
         ; tool_name = Some "lookup"
         }
     ; ContentBlockDelta { index = 1; delta = InputJsonDelta {|{"city":|} }
     ] -> ()
   | _ -> Alcotest.fail "expected separate thinking and tool argument events");
  let second =
    parse_openai_chunk_exn
      {|{"id":"chatcmpl-1","model":"qwen3.5:397b","choices":[{"delta":{"reasoning":"done","content":"visible","tool_calls":[{"index":0,"function":{"arguments":"\"Seoul\"}"}}]},"finish_reason":null}]}|}
  in
  let second_events, _ =
    Agent_core.Llm_provider.Streaming.openai_chunk_to_events state second
  in
  let finish =
    parse_openai_chunk_exn
      {|{"id":"chatcmpl-1","model":"qwen3.5:397b","choices":[{"delta":{},"finish_reason":"tool_calls"}]}|}
  in
  let finish_events, _ =
    Agent_core.Llm_provider.Streaming.openai_chunk_to_events state finish
  in
  let acc = Agent_core.Llm_provider.Complete_stream_acc.create_stream_acc () in
  List.iter
    (Agent_core.Llm_provider.Complete_stream_acc.accumulate_event acc)
    (first_events @ second_events @ finish_events);
  match Agent_core.Llm_provider.Complete_stream_acc.finalize_stream_acc acc with
  | Error _ -> Alcotest.fail "expected finalized interleaved stream"
  | Ok result ->
    Alcotest.(check bool) "stop reason" true (result.stop_reason = StopToolUse);
    (match result.content with
     | [ Thinking { content = "plan-done"; _ }
       ; ToolUse { id = "call_1"; name = "lookup"; input }
       ; Text "visible"
       ] ->
       Alcotest.(check bool) "tool args" true (input = `Assoc [ "city", `String "Seoul" ])
     | _ ->
       Alcotest.fail "expected thinking, tool use, and visible text to stay separated")
;;

let parse_anthropic_event_exn ?event_type data =
  match Agent_core.Llm_provider.Streaming.parse_sse_event event_type data with
  | Some event -> event
  | None -> Alcotest.fail "expected Anthropic SSE event"
;;

let test_anthropic_interleaved_thinking_tool_text_finalizes () =
  let module Acc = Agent_core.Llm_provider.Complete_stream_acc in
  let raw_events =
    [ parse_anthropic_event_exn
        {|{"type":"message_start","message":{"id":"msg_anth","model":"claude-sonnet-5","usage":{"input_tokens":11}}}|}
    ; parse_anthropic_event_exn
        {|{"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":""}}|}
    ; parse_anthropic_event_exn
        {|{"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"plan-"}}|}
    ; parse_anthropic_event_exn
        {|{"type":"content_block_start","index":1,"content_block":{"type":"tool_use","id":"toolu_1","name":"lookup","input":{}}}|}
    ; parse_anthropic_event_exn
        {|{"type":"content_block_delta","index":1,"delta":{"type":"input_json_delta","partial_json":"{\"city\":"}}|}
    ; parse_anthropic_event_exn
        {|{"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"done"}}|}
    ; parse_anthropic_event_exn
        {|{"type":"content_block_delta","index":1,"delta":{"type":"input_json_delta","partial_json":"\"Seoul\"}"}}|}
    ; parse_anthropic_event_exn
        {|{"type":"content_block_start","index":2,"content_block":{"type":"text","text":""}}|}
    ; parse_anthropic_event_exn
        {|{"type":"content_block_delta","index":2,"delta":{"type":"text_delta","text":"visible"}}|}
    ; parse_anthropic_event_exn
        {|{"type":"message_delta","delta":{"stop_reason":"tool_use"},"usage":{"output_tokens":7}}|}
    ; parse_anthropic_event_exn {|{"type":"message_stop"}|}
    ]
  in
  let acc = Acc.create_stream_acc () in
  List.iter (Acc.accumulate_event acc) raw_events;
  match Acc.finalize_stream_acc acc with
  | Error _ -> Alcotest.fail "expected finalized Anthropic interleaved stream"
  | Ok result ->
    Alcotest.(check bool) "stop reason" true (result.stop_reason = StopToolUse);
    (match result.content with
     | [ Thinking { content = "plan-done"; _ }
       ; ToolUse { id = "toolu_1"; name = "lookup"; input }
       ; Text "visible"
       ] ->
       Alcotest.(check bool) "tool args" true (input = `Assoc [ "city", `String "Seoul" ])
     | _ ->
       Alcotest.fail "expected thinking, tool use, and visible text to stay separated")
;;

(* ------------------------------------------------------------------ *)
(* emit_synthetic_events                                                *)
(* ------------------------------------------------------------------ *)

let collect_events response =
  let events = ref [] in
  Agent_core.Llm_provider.Streaming.emit_synthetic_events response (fun evt ->
    events := evt :: !events);
  List.rev !events
;;

let test_synthetic_message_frames () =
  let usage_value = Alcotest.testable pp_api_usage ( = ) in
  let stop = Alcotest.testable pp_stop_reason ( = ) in
  let check id model usage stop_reason text =
    let content = Option.to_list (Option.map (fun s -> Text s) text) in
    let response = { id; model; usage; stop_reason; content; unreadable_tool_uses = []; telemetry = None } in
    match collect_events response with
    | MessageStart header :: events ->
      Alcotest.(check (pair string string)) "reported identity" (id, model) (header.id, header.model);
      Alcotest.(check (option usage_value)) "reported usage" usage header.usage;
      let tail =
        match text, events with
        | None, tail -> tail
        | Some expected,
          ContentBlockStart { index = 0; content_type = "text"; tool_id = None; tool_name = None }
          :: ContentBlockDelta { index = 0; delta = TextDelta observed }
          :: ContentBlockStop { index = 0 } :: tail ->
          Alcotest.(check string) "text delivered between start and stop" expected observed;
          tail
        | Some _, _ -> Alcotest.fail "incomplete text block"
      in
      (match tail with
       | [ MessageDelta { stop_reason = observed; usage = None }; MessageStop ] ->
         Alcotest.(check (option stop)) "terminal reason" (Some stop_reason) observed
       | _ -> Alcotest.fail "expected terminal delta and stop")
    | _ -> Alcotest.fail "expected message start"
  in
  check "" "model" None EndTurn None;
  check "message" "" (Some (make_usage 100 50)) MaxTokens (Some (String.make 1000 'x'));
  check "sequence" "model" None StopSequence (Some "stop")
;;

let test_synthetic_blocks_reassemble () =
  let module Wire = Agent_core.Llm_provider.Types in
  let module Acc = Agent_core.Llm_provider.Complete_stream_acc in
  let response : api_response =
    { id = "mixed"; model = "test"; stop_reason = StopToolUse; unreadable_tool_uses = []
    ; usage = Some { (make_usage 100 50) with cache_creation_input_tokens = 10; cache_read_input_tokens = 5 }
    ; telemetry = None
    ; content =
        [ Thinking { signature = Some "signature"; content = "reason" }
        ; Text "answer"
        ; ToolUse { id = "first"; name = "lookup"; input = `Assoc [ "city", `String "Seoul" ] }
        ; Image { media_type = "image/png"; source = Base64 "aW1n" }
        ; Document { media_type = "application/pdf"; source = Base64 "cGRm" }
        ; Audio { media_type = "audio/wav"; source = Base64 "YXVk" }
        ; ToolUse { id = "second"; name = "calculate"; input = `Assoc [ "x", `Int 42 ] }
        ]
    }
  in
  let events = collect_events response in
  (match events with
   | MessageStart _ :: ContentBlockStart { index = 0; content_type = "thinking"; _ }
     :: ContentBlockDelta { index = 0; delta = ThinkingDelta "reason" }
     :: ContentBlockDelta { index = 0; delta = ThinkingSignatureDelta "signature" }
     :: ContentBlockStop { index = 0 } :: _ -> ()
   | _ -> Alcotest.fail "signed reasoning was not framed in order");
  let starts = List.filter_map (function
    | ContentBlockStart { index; tool_id; tool_name; _ } -> Some (index, tool_id, tool_name)
    | _ -> None) events in
  let stops = List.filter_map (function ContentBlockStop { index } -> Some index | _ -> None) events in
  let indices = List.mapi (fun index _ -> index) response.content in
  Alcotest.(check (list (triple int (option string) (option string))))
    "only tool blocks announce tool identities"
    [ 0, None, None; 1, None, None; 2, Some "first", Some "lookup"
    ; 3, None, None; 4, None, None; 5, None, None; 6, Some "second", Some "calculate" ]
    starts;
  Alcotest.(check (list int)) "each block closes in order" indices stops;
  let snapshots = List.filter_map (function
    | ContentBlockDelta { index; delta = InputJsonSnapshot _ } -> Some index
    | _ -> None) events in
  Alcotest.(check (list int)) "tool arguments arrive as snapshots" [2; 6] snapshots;
  let acc = Acc.create_stream_acc () in
  List.iter (Acc.accumulate_event acc) events;
  match Acc.finalize_stream_acc acc with
  | Error _ -> Alcotest.fail "consumer rejected the synthetic stream"
  | Ok assembled ->
    let block = Alcotest.testable Wire.pp_content_block ( = ) in
    Alcotest.(check (list block)) "content, tool identities and media bytes" response.content assembled.content;
    Alcotest.(check (option (testable pp_api_usage ( = )))) "usage counted once" response.usage assembled.usage;
    Alcotest.(check (testable pp_stop_reason ( = ))) "tool stop retained" StopToolUse assembled.stop_reason
;;

(* ------------------------------------------------------------------ *)
(* Test runner                                                          *)
(* ------------------------------------------------------------------ *)

let () =
  let open Alcotest in
  run
    "streaming"
    [ ( "usage_tracking"
      , [ test_case "empty_usage" `Quick test_empty_usage
        ; test_case "add_usage_basic" `Quick test_add_usage_basic
        ; test_case "add_usage_multiple" `Quick test_add_usage_multiple
        ; test_case "add_usage_zero_tokens" `Quick test_add_usage_zero_tokens
        ; test_case "add_usage_immutable" `Quick test_add_usage_immutable
        ] )
    ; ( "sse_event_types"
      , [ test_case "message_start" `Quick test_sse_message_start
        ; test_case "content_block_delta_text" `Quick test_sse_content_block_delta_text
        ; test_case "message_stop" `Quick test_sse_message_stop
        ; test_case "ping" `Quick test_sse_ping
        ; test_case "sse_error" `Quick test_sse_error
        ] )
    ; ( "openai_provider_error_finish"
      , [ test_case
            "missing provider message keeps raw evidence separate"
            `Quick
            test_missing_provider_message_does_not_promote_raw
        ; test_case
            "mid-stream error declares its status"
            `Quick
            test_openai_mid_stream_error_declares_status
        ; test_case
            "error finish without an error object"
            `Quick
            test_openai_error_finish_without_error_object
        ; test_case
            "error finish with a choice error"
            `Quick
            test_openai_error_finish_with_choice_error
        ; test_case "a stop finish stays a chunk" `Quick test_openai_normal_finish_stays_a_chunk
        ] )
    ; ( "parse_sse_event"
      , [ test_case "message_start" `Quick test_parse_message_start
        ; test_case "content_block_start" `Quick test_parse_content_block_start
        ; test_case "content_block_delta_text" `Quick test_parse_content_block_delta_text
        ; test_case
            "content_block_delta_thinking"
            `Quick
            test_parse_content_block_delta_thinking
        ; test_case
            "content_block_delta_signature"
            `Quick
            test_parse_content_block_delta_signature
        ; test_case
            "redacted_thinking_block_start"
            `Quick
            test_parse_redacted_thinking_block_start
        ; test_case
            "content_block_delta_input_json"
            `Quick
            test_parse_content_block_delta_input_json
        ; test_case
            "content_block_delta_unknown_fails_closed"
            `Quick
            test_parse_content_block_delta_unknown_fails_closed
        ; test_case "content_block_stop" `Quick test_parse_content_block_stop
        ; test_case "message_delta_end_turn" `Quick test_parse_message_delta_end_turn
        ; test_case "message_stop" `Quick test_parse_message_stop
        ; test_case "ping" `Quick test_parse_ping
        ; test_case "error_event" `Quick test_parse_error_event
        ; test_case "invalid frames preserve payload and reason" `Quick test_parse_invalid_payloads
        ; test_case "unknown_event_type" `Quick test_parse_unknown_event_type
        ; test_case "message_start_with_cache" `Quick test_parse_message_start_with_cache
        ; test_case "explicit_event_type" `Quick test_parse_with_explicit_event_type
        ; test_case "message_delta_with_cache" `Quick test_message_delta_with_cache_usage
        ; test_case
            "message_start_missing_output"
            `Quick
            test_message_start_missing_output_tokens
        ; test_case
            "openai_compat interleaved reasoning/tool deltas"
            `Quick
            test_openai_compat_interleaved_reasoning_and_tool_deltas
        ; test_case
            "anthropic interleaved thinking/tool/text finalizes"
            `Quick
            test_anthropic_interleaved_thinking_tool_text_finalizes
        ] )
    ; ( "emit_synthetic_events"
      , [ test_case "empty and text message frames" `Quick test_synthetic_message_frames
        ; test_case "mixed blocks reach the stream consumer" `Quick test_synthetic_blocks_reassemble
        ] )
    ]
;;
