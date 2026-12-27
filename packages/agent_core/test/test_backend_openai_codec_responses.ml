open Llm_provider
open Types
open Test_backend_openai_codec_fixture

module Parse = Backend_openai_parse
module Responses = Backend_openai_responses
module Serialize = Backend_openai_serialize

let reasoning_source_for_config config =
  match Reasoning_dialect.reasoning_source_for_provider_config config with
  | Ok source -> source
  | Error detail -> Alcotest.failf "invalid reasoning source fixture: %s" detail
;;

let responses_response_json () =
  `Assoc
    [ "id", `String "resp_123"
    ; "model", `String "gpt-5.5"
    ; "status", `String "completed"
    ; ( "output"
      , `List
          [ `Assoc
              [ "id", `String "rs_1"
              ; "type", `String "reasoning"
              ; ( "summary"
                , `List
                    [ `Assoc
                        [ "type", `String "summary_text"
                        ; "text", `String "Need current weather before answering."
                        ]
                    ] )
              ]
          ; `Assoc
              [ "id", `String "fc_1"
              ; "type", `String "function_call"
              ; "call_id", `String "call_weather"
              ; "name", `String "get_weather"
              ; "arguments", `String {|{"city":"Paris"}|}
              ]
          ] )
    ; ( "usage"
      , `Assoc
          [ "input_tokens", `Int 12
          ; "output_tokens", `Int 8
          ; "output_tokens_details", `Assoc [ "reasoning_tokens", `Int 3 ]
          ] )
    ]
;;

let responses_with_output output =
  `Assoc
    [ "id", `String "resp_bad"
    ; "model", `String "gpt-5.5"
    ; "status", `String "completed"
    ; "output", `List output
    ]
;;

let expect_responses_parse_error label expected json =
  match Responses.parse_response_result (Yojson.Safe.to_string json) with
  | Error { detail; _ } -> check_string label expected detail
  | Ok _ -> Alcotest.fail (label ^ " should fail closed")
;;

let test_responses_parse_reasoning_and_function_call () =
  match
    Responses.parse_response_result (responses_response_json () |> Yojson.Safe.to_string)
  with
  | Error { detail; _ } -> Alcotest.fail ("unexpected responses parse error: " ^ detail)
  | Ok { response; _ } ->
    check_string "id" "resp_123" response.id;
    check_string "model" "gpt-5.5" response.model;
    check_bool "stop tool use" true (response.stop_reason = StopToolUse);
    (match response.content with
     | [ Thinking { signature; content }; ToolUse { id; name; input } ] ->
       check_bool "thinking unsigned" true (signature = None);
       check_string "thinking content" "Need current weather before answering." content;
       check_string "tool call_id" "call_weather" id;
       check_string "tool name" "get_weather" name;
       check_string "tool arg" "Paris" (member "city" input |> to_string)
     | _ -> Alcotest.fail "expected reasoning summary followed by function_call");
    (match response.usage with
     | Some usage ->
       check_int "input tokens" 12 usage.input_tokens;
       check_int "output tokens" 8 usage.output_tokens
     | None -> Alcotest.fail "expected usage");
    (match response.telemetry with
     | Some telemetry ->
       Alcotest.(check (option int))
         "reasoning tokens"
         (Some 3)
         telemetry.reasoning_tokens
     | None -> Alcotest.fail "expected telemetry")
;;

let test_responses_ignores_hosted_tool_item_and_preserves_message () =
  let json =
    responses_with_output
      [ `Assoc
          [ "id", `String "ws_1"
          ; "type", `String "web_search_call"
          ; "status", `String "completed"
          ]
      ; `Assoc
          [ "id", `String "msg_1"
          ; "type", `String "message"
          ; "role", `String "assistant"
          ; ( "content"
            , `List
                [ `Assoc
                    [ "type", `String "output_text"
                    ; "text", `String "It is sunny in Paris."
                    ]
                ] )
          ]
      ]
  in
  match Responses.parse_response_result (Yojson.Safe.to_string json) with
  | Error { detail; _ } -> Alcotest.fail ("unexpected responses parse error: " ^ detail)
  | Ok { response; _ } ->
    check_bool "stop end turn" true (response.stop_reason = EndTurn);
    (match response.content with
     | [ Text text ] -> check_string "message text" "It is sunny in Paris." text
     | _ -> Alcotest.fail "expected hosted-tool item skipped and message preserved")
;;

let test_responses_rejects_function_call_missing_call_id () =
  expect_responses_parse_error
    "missing call_id"
    "malformed_responses_function_call:missing_call_id"
    (responses_with_output
       [ `Assoc
           [ "id", `String "fc_item_1"
           ; "type", `String "function_call"
           ; "name", `String "get_weather"
           ; "arguments", `String {|{"city":"Paris"}|}
           ]
       ])
;;

(* A function_call whose argument text is not one JSON object is a call the
   model made that cannot run. The response stands; the call waits in the
   unreadable list at its place among the calls, and its replay group holds no
   block. *)
let expect_responses_unreadable label ~arguments ~expect_problem =
  let call id args =
    `Assoc
      [ "id", `String ("fc_" ^ id)
      ; "type", `String "function_call"
      ; "call_id", `String id
      ; "name", `String "get_weather"
      ; "arguments", `String args
      ]
  in
  let json =
    responses_with_output
      [ call "call_ok" {|{"city":"Seoul"}|}; call "call_weather" arguments ]
  in
  match Responses.parse_response_result (Yojson.Safe.to_string json) with
  | Error { detail; _ } -> Alcotest.failf "%s: the response stands: %s" label detail
  | Ok { response; _ } ->
    (match response.content with
     | [ ToolUse { id; _ } ] -> check_string (label ^ " readable call") "call_ok" id
     | _ -> Alcotest.fail (label ^ ": expected the readable call alone in content"));
    (match response.unreadable_tool_uses with
     | [ call ] ->
       check_string (label ^ " id") "call_weather" call.tool_use_id;
       check_string (label ^ " text") arguments call.arguments;
       Alcotest.(check int) (label ^ " place") 1 call.tool_use_ordinal;
       check_bool (label ^ " problem") true (expect_problem call.arguments_problem)
     | _ -> Alcotest.fail (label ^ ": expected one unreadable call"));
    check_bool (label ^ " tool stop") true (response.stop_reason = StopToolUse)
;;

let test_responses_keeps_function_call_non_object_arguments_unreadable () =
  expect_responses_unreadable
    "non-object arguments"
    ~arguments:{|["Paris"]|}
    ~expect_problem:(function
      | Tool_call_input.Not_object -> true
      | Tool_call_input.Invalid_json _ -> false)
;;

let test_responses_keeps_function_call_malformed_arguments_unreadable () =
  expect_responses_unreadable
    "malformed arguments"
    ~arguments:{|{"city":"Par|}
    ~expect_problem:(function
      | Tool_call_input.Invalid_json _ -> true
      | Tool_call_input.Not_object -> false)
;;

(* Regression for Codex P2 (#2048): a Responses result whose generation was cut
   off (status="incomplete", incomplete_details.reason="max_output_tokens") can
   still carry a [function_call] item with truncated arguments. The stop reason
   must surface the cut-off ([MaxTokens]) rather than [StopToolUse], so the agent
   does not execute partial/invalid tool arguments. Before the fix,
   [has_tool_calls] short-circuited to [StopToolUse] before the status was
   examined. *)
let responses_incomplete_with_function_call_json () =
  `Assoc
    [ "id", `String "resp_inc"
    ; "model", `String "gpt-5.5"
    ; "status", `String "incomplete"
    ; "incomplete_details", `Assoc [ "reason", `String "max_output_tokens" ]
    ; ( "output"
      , `List
          [ `Assoc
              [ "id", `String "fc_1"
              ; "type", `String "function_call"
              ; "call_id", `String "call_weather"
              ; "name", `String "get_weather"
              ; "arguments", `String {|{"city":"Par|}
              ]
          ] )
    ; "usage", `Assoc [ "input_tokens", `Int 12; "output_tokens", `Int 256 ]
    ]
;;

let test_responses_incomplete_status_wins_over_function_call () =
  match
    Responses.parse_response_result
      (responses_incomplete_with_function_call_json () |> Yojson.Safe.to_string)
  with
  | Error { detail; _ } -> Alcotest.fail ("unexpected responses parse error: " ^ detail)
  | Ok { response; _ } ->
    check_bool
      "incomplete max_output_tokens maps to MaxTokens, not StopToolUse"
      true
      (response.stop_reason = MaxTokens);
    (* The partial function_call must be dropped from content so the pipeline
       does not append a dangling ToolUse (which a later turn would repair with a
       synthetic error ToolResult). Codex P2 follow-up on #2073. *)
    check_bool
      "partial function_call suppressed from incomplete response content"
      false
      (List.exists
         (function
           | Llm_provider.Types.ToolUse _ -> true
           | _ -> false)
         response.content)
;;

let test_responses_completed_with_unfinished_call () =
  let message =
    Yojson.Safe.from_string
      {|{"type":"message","role":"assistant","phase":"commentary","content":[{"type":"output_text","text":"checking"}]}|}
  in
  let call id status arguments =
    `Assoc
      [ "type", `String "function_call"
      ; "call_id", `String id
      ; "name", `String "lookup"
      ; "status", status
      ; "arguments", `String arguments
      ]
  in
  let parse output =
    match Responses.parse_response_result (Yojson.Safe.to_string (responses_with_output output)) with
    | Ok { response; _ } -> response
    | Error { detail; _ } -> Alcotest.fail detail
  in
  let kept = call "kept" (`String "completed") {|{"q":1}|} in
  let check_call status arguments =
    let skipped = call "skipped" status arguments in
    let alone = parse [ message; skipped ] in
    check_bool "only the message survives" true (alone.content = [ Text "checking" ]);
    check_bool "no call to retry" true (alone.unreadable_tool_uses = []);
    check_bool "the message ends the turn" true (alone.stop_reason = EndTurn);
    let mixed = parse [ message; skipped; kept ] in
    check_bool "keep the completed call" true
      (mixed.content =
         [ Text "checking"; ToolUse { id = "kept"; name = "lookup"; input = `Assoc [ "q", `Int 1 ] } ]);
    check_bool "no partial arguments to repair" true (mixed.unreadable_tool_uses = []);
    check_bool "the completed call needs a result" true (mixed.stop_reason = StopToolUse);
    check_bool "replay the message phase and the completed call" true
      (Option.bind mixed.telemetry (fun t -> t.response_replay)
       = Some
           [ { Response_replay.kind = Message Commentary; content_count = 1 }
           ; { Response_replay.kind = Function_call; content_count = 1 }
           ])
  in
  List.iter (check_call (`String "incomplete")) [ ""; {|{"q":|}; {|{"q":2}|} ];
  check_call (`String "in_progress") "{}";
  check_call `Null "{}";
  let omitted =
    `Assoc
      [ "type", `String "function_call"
      ; "call_id", `String "implicit"
      ; "name", `String "lookup"
      ; "arguments", `String "{}"
      ]
  in
  check_bool "a provider may omit the status of a completed call" true
    ((parse [ omitted ]).content =
       [ ToolUse { id = "implicit"; name = "lookup"; input = `Assoc [] } ])
;;

let test_responses_stop_reason_ssot_status_table () =
  List.iter
    (fun (wire, expected) ->
       check_bool ("typed Responses status " ^ wire) true
         (Responses_stop_reason.status_of_wire wire = expected))
    [ "queued", Responses_stop_reason.Queued
    ; "in_progress", Responses_stop_reason.In_progress
    ; "completed", Responses_stop_reason.Completed
    ; "failed", Responses_stop_reason.Failed
    ; "incomplete", Responses_stop_reason.Incomplete
    ; "cancelled", Responses_stop_reason.Cancelled
    ; "future_status", Responses_stop_reason.Other "future_status"
    ; "COMPLETED", Responses_stop_reason.Completed
    ];
  check_bool
    "failed message wins over tool calls"
    true
    (Responses_stop_reason.of_status
       ~status:(Some "failed")
       ~incomplete_reason:None
       ~failed_message:(Some "quota exhausted")
       ~has_tool_calls:true
     = Some (Unknown "quota exhausted"));
  check_bool
    "completed with tool calls is tool use"
    true
    (Responses_stop_reason.of_status
       ~status:(Some "completed")
       ~incomplete_reason:None
       ~failed_message:None
       ~has_tool_calls:true
     = Some StopToolUse);
  check_bool
    "unknown status without tools is preserved"
    true
    (Responses_stop_reason.of_status
       ~status:(Some "queued")
       ~incomplete_reason:None
       ~failed_message:None
       ~has_tool_calls:false
     = Some (Unknown "queued"));
  check_bool
    "missing status stays absent"
    true
    (Responses_stop_reason.of_status
       ~status:None
       ~incomplete_reason:None
       ~failed_message:None
       ~has_tool_calls:true
     = None);
  match
    Backend_openai_responses.parse_response_result
      {|{"id":"resp-missing-status","model":"m","output":[]}|}
  with
  | Error { detail = "malformed_openai_responses:missing_status"; _ } -> ()
  | Error { detail; _ } -> Alcotest.fail ("unexpected missing-status error: " ^ detail)
  | Ok _ -> Alcotest.fail "missing Responses status must fail closed"
;;

let test_responses_lifecycle_is_distinct_from_stop_reason () =
  let parse body =
    match Responses.parse_response_result body with
    | Ok parsed -> parsed
    | Error { detail; _ } -> Alcotest.fail ("unexpected Responses parse error: " ^ detail)
  in
  let partial = parse
    {|{"status":"queued","error":null,"output":[{"type":"message","role":"assistant","content":[{"type":"refusal","refusal":"not yet"}]}]}|} in
  check_bool "partial refusal does not erase queued status" true
    (partial.lifecycle = Responses.Observed_status Responses_stop_reason.Queued);
  check_bool "canonical stop still carries the refusal" true
    (partial.response.stop_reason = Refusal);
  List.iter (fun (body, expected) ->
    let parsed = parse body in
    check_bool "same-parse Responses lifecycle" true (parsed.lifecycle = expected))
    [ {|{"status":"in_progress","output":[]}|},
        Responses.Observed_status Responses_stop_reason.In_progress
    ; {|{"status":"completed","error":null,"output":[]}|},
        Responses.Observed_status Responses_stop_reason.Completed
    ; {|{"status":"new_status","output":[]}|},
        Responses.Observed_status (Responses_stop_reason.Other "new_status")
    ; {|{"status":"completed","status":"queued","output":[]}|},
        Responses.Ambiguous_envelope
    ; {|{"status":"completed","error":null,"error":null,"output":[]}|},
        Responses.Ambiguous_envelope
    ; {|{"status":"completed","error":42,"output":[]}|},
        Responses.Ambiguous_envelope
    ; {|{"status":"completed","error":false,"output":[]}|},
        Responses.Ambiguous_envelope
    ; {|{"status":"completed","error":[],"output":[]}|},
        Responses.Ambiguous_envelope
    ];
  List.iter (fun (body, expected) ->
    match Responses.parse_response_result body with
    | Error { lifecycle; _ } -> check_bool "parse failure retains lifecycle" true
        (lifecycle = expected)
    | Ok _ -> Alcotest.fail "expected an unreadable Responses payload")
    [ {|{"status":"in_progress","output":[{"type":"function_call"}]}|},
        Responses.Observed_status Responses_stop_reason.In_progress
    ; {|{"status":"failed","error":{"message":"unavailable"}}|},
        Responses.Ambiguous_envelope
    ; {|{"output":[]}|}, Responses.Ambiguous_envelope
    ; {|{"status":"completed","status":"queued","output":[{}]}|},
        Responses.Ambiguous_envelope
    ; {|{"status":|}, Responses.Unreadable_json
    ]
;;

let test_sync_openai_cache_write_breakdown () =
  let body =
    {|{"id":"chat_cache_mixed","model":"gpt-5.6-sol","choices":[{"index":0,"finish_reason":"stop","message":{"role":"assistant","content":"done"}}],"usage":{"prompt_tokens":12000,"completion_tokens":0,"prompt_tokens_details":{"cached_tokens":4000,"cache_write_tokens":7000,"cache_write_tokens_details":{"ttl_30m_tokens":3000,"ttl_12h_tokens":4000}}}}|}
  in
  match Parse.parse_openai_response_result body with
  | Ok { telemetry = Some tel; _ } ->
    (match tel.cache_write_breakdown with
     | Some breakdown ->
       check_int "sync OpenAI 30m writes" 3000 breakdown.provider_default_input_tokens;
       check_int "sync OpenAI 1h writes" 0 breakdown.one_hour_input_tokens;
       check_int "sync OpenAI 12h writes" 4000 breakdown.twelve_hour_input_tokens
     | None -> Alcotest.fail "expected sync OpenAI cache-write breakdown")
  | Ok { telemetry = None; _ } -> Alcotest.fail "expected sync OpenAI telemetry"
  | Error error -> Alcotest.fail (Parse.parse_error_to_string error)
;;

let test_cache_write_rejected_sibling () =
  let details =
    {|{"cache_write_tokens":10,"cache_write_tokens_details":{"ttl_30m_tokens":10,"ttl_12h_tokens":-1}}|}
  in
  let verify label (allocation : cache_write_breakdown option) =
    match allocation with
    | None -> Alcotest.fail (label ^ " dropped the rejected report")
    | Some counts ->
      check_bool label true (counts.rejected_fields = [ Twelve_hour_bucket ]);
      check_int "retained default allocation" 10 counts.provider_default_input_tokens;
      check_int "no allocation for negative counts" 0 counts.twelve_hour_input_tokens
  in
  let chat =
    {|{"id":"c","model":"m","choices":[{"index":0,"finish_reason":"stop","message":{"role":"assistant","content":"ok"}}],"usage":{"prompt_tokens":10,"completion_tokens":1,"prompt_tokens_details":|}
    ^ details ^ "}}"
  in
  (match Parse.parse_openai_response_result chat with
   | Ok {telemetry=Some t; _} -> verify "chat" t.cache_write_breakdown
   | _ -> Alcotest.fail "missing chat usage");
  let answer =
    {|{"id":"r","model":"m","status":"completed","output":[{"type":"message","role":"assistant","content":[{"type":"output_text","text":"ok"}]}],"usage":{"input_tokens":10,"output_tokens":1,"input_tokens_details":|}
    ^ details ^ "}}"
  in
  (match Responses.parse_response_result answer with
   | Ok {response={telemetry=Some t; _}; _} -> verify "responses" t.cache_write_breakdown
   | _ -> Alcotest.fail "missing responses usage");
  let state = Streaming.create_openai_stream_state ~provider:"openai_compat" ~model:"m" () in
  let frame = {|{"type":"response.completed","response":|} ^ answer ^ "}" in
  let events, _ = Streaming.responses_sse_to_events state (Some "response.completed") frame in
  let allocation = List.find_map (function
    | MessageDelta {usage=Some usage; _} -> usage.cache_write_breakdown
    | _ -> None) events in
  verify "responses stream" allocation
;;

let test_responses_parse_cache_write_and_reasoning_tokens () =
  let body =
    {|{"id":"resp_cache_1","model":"gpt-5.6-sol","status":"completed","output":[{"type":"message","role":"assistant","content":[{"type":"output_text","text":"done"}]}],"usage":{"input_tokens":2000,"output_tokens":180,"input_tokens_details":{"cached_tokens":1200,"cache_write_tokens":500,"cache_write_tokens_details":{"ttl_30m_tokens":300,"ttl_12h_tokens":200}},"output_tokens_details":{"reasoning_tokens":95}}}|}
  in
  (match Responses.parse_response_result body with
   | Ok parsed ->
     (match parsed.response.usage with
      | Some u ->
        check_int "responses input" 2000 u.input_tokens;
        check_int "responses output" 180 u.output_tokens;
        check_int "responses cache_read" 1200 u.cache_read_input_tokens;
        check_int "responses cache_write" 500 u.cache_creation_input_tokens
      | None -> Alcotest.fail "expected responses usage");
     (match parsed.response.telemetry with
      | Some tel ->
        Alcotest.(check (option int)) "responses reasoning" (Some 95) tel.reasoning_tokens;
        Alcotest.(check (option string))
          "responses has no upstream_provider"
          None
          tel.upstream_provider;
        (match tel.cache_write_breakdown with
         | Some breakdown ->
           check_int "responses 30m writes" 300 breakdown.provider_default_input_tokens;
           check_int "responses 1h writes" 0 breakdown.one_hour_input_tokens;
           check_int "responses 12h writes" 200 breakdown.twelve_hour_input_tokens
         | None -> Alcotest.fail "expected responses cache-write breakdown")
      | None -> Alcotest.fail "expected responses telemetry")
   | Error { detail; _ } -> Alcotest.fail ("unexpected parse error: " ^ detail));
  (* Pre-5.6 Responses payload without cache_write_tokens parses cleanly with 0. *)
  let legacy_body =
    {|{"id":"resp_cache_0","model":"gpt-5.5","status":"completed","output":[{"type":"message","role":"assistant","content":[{"type":"output_text","text":"ok"}]}],"usage":{"input_tokens":50,"output_tokens":10,"input_tokens_details":{"cached_tokens":20}}}|}
  in
  match Responses.parse_response_result legacy_body with
  | Ok parsed ->
    (match parsed.response.usage with
     | Some u ->
       check_int "legacy cache_write is 0" 0 u.cache_creation_input_tokens;
       check_int "legacy cache_read" 20 u.cache_read_input_tokens
     | None -> Alcotest.fail "expected legacy responses usage")
  | Error { detail; _ } -> Alcotest.fail ("unexpected legacy parse error: " ^ detail)
;;

let test_responses_preserves_encrypted_reasoning_item_for_replay () =
  let encrypted_reasoning_item =
    `Assoc
      [ "id", `String "rs_1"
      ; "type", `String "reasoning"
      ; "status", `String "completed"
      ; ( "summary"
        , `List
            [ `Assoc
                [ "type", `String "summary_text"
                ; "text", `String "Need current weather before answering."
                ]
            ] )
      ; "encrypted_content", `String "enc_reasoning_123"
      ]
  in
  let json =
    `Assoc
      [ "id", `String "resp_123"
      ; "model", `String "gpt-5.5"
      ; "status", `String "completed"
      ; ( "output"
        , `List
            [ encrypted_reasoning_item
            ; `Assoc
                [ "id", `String "fc_1"
                ; "type", `String "function_call"
                ; "call_id", `String "call_weather"
                ; "name", `String "get_weather"
                ; "arguments", `String {|{"city":"Paris"}|}
                ]
            ] )
      ]
  in
  match Responses.parse_response_result (Yojson.Safe.to_string json) with
  | Error { detail; _ } -> Alcotest.fail ("unexpected responses parse error: " ^ detail)
  | Ok { response; _ } ->
    (match response.content with
     | [ RedactedThinking raw; ToolUse { id; name; input } ] ->
       let raw_json = Yojson.Safe.from_string raw in
       check_string "raw type" "reasoning" (member "type" raw_json |> to_string);
       check_string "raw id" "rs_1" (member "id" raw_json |> to_string);
       check_string
         "raw encrypted content"
         "enc_reasoning_123"
         (member "encrypted_content" raw_json |> to_string);
       check_string "tool call_id" "call_weather" id;
       check_string "tool name" "get_weather" name;
       check_string "tool arg" "Paris" (member "city" input |> to_string)
     | _ -> Alcotest.fail "expected raw encrypted reasoning followed by function_call");
    let config =
      Provider_config.make
        ~kind:OpenAI_compat
        ~model_id:"gpt-5.5"
        ~base_url:"https://api.openai.com"
        ~request_path:"/v1/responses"
        ~max_tokens:128
        ()
    in
    let messages =
      [ msg User [ Text "weather?" ]
      ; msg Assistant response.content
      ; msg
          Tool
          [ ToolResult
              { tool_use_id = "call_weather"
              ; content = {|{"temp_c":12}|}
              ; outcome = Tool_succeeded
              ; json = Some (`Assoc [ "temp_c", `Int 12 ])
              ; content_blocks = None
              }
          ]
      ]
      |> stamp_reasoning_history (reasoning_source_for_config config)
    in
    let body = Responses.build_request ~config ~messages () |> Yojson.Safe.from_string in
    Alcotest.(check (list string))
      "include encrypted reasoning"
      [ "reasoning.encrypted_content" ]
      (member "include" body |> to_list |> List.map to_string);
    let input = member "input" body |> to_list in
    check_int "input items" 4 (List.length input);
    let reasoning = List.nth input 1 in
    check_string "replayed type" "reasoning" (member "type" reasoning |> to_string);
    check_string "replayed id" "rs_1" (member "id" reasoning |> to_string);
    check_string
      "replayed encrypted content"
      "enc_reasoning_123"
      (member "encrypted_content" reasoning |> to_string);
    check_string
      "function call item"
      "function_call"
      (List.nth input 2 |> member "type" |> to_string);
    check_string
      "function output item"
      "function_call_output"
      (List.nth input 3 |> member "type" |> to_string)
;;

let test_responses_build_request_round_trips_tool_result_items () =
  let config =
    Provider_config.make
      ~kind:OpenAI_compat
      ~model_id:"gpt-6.2-sol"
      ~base_url:"https://api.openai.com"
      ~request_path:"/v1/responses"
      ~enable_thinking:true
      ~max_tokens:128
      ~model_capabilities_override:(require_model_capabilities "gpt-6.2-sol")
      ()
  in
  let tool =
    `Assoc
      [ "name", `String "get_weather"
      ; "description", `String "weather lookup"
      ; "input_schema", `Assoc [ "type", `String "object" ]
      ; "strict", `Bool true
      ]
  in
  let messages =
    [ msg User [ Text "weather?" ]
    ; msg
        Assistant
        [ Thinking { signature = None; content = "Need a tool." }
        ; ToolUse
            { id = "call_weather"
            ; name = "get_weather"
            ; input = `Assoc [ "city", `String "Paris" ]
            }
        ]
    ; msg
        Tool
        [ ToolResult
            { tool_use_id = "call_weather"
            ; content = {|{"temp_c":12}|}
            ; outcome = Tool_succeeded
            ; json = Some (`Assoc [ "temp_c", `Int 12 ])
            ; content_blocks = None
            }
        ]
    ]
    |> stamp_reasoning_history (reasoning_source_for_config config)
  in
  let body =
    Responses.build_request ~config ~messages ~tools:[ tool ] ()
    |> Yojson.Safe.from_string
  in
  check_string "model" "gpt-6.2-sol" (member "model" body |> to_string);
  check_int "max output" 128 (member "max_output_tokens" body |> to_int);
  check_bool
    "generic reasoning does not request encrypted content"
    true
    (member "include" body = `Null);
  let input = member "input" body |> to_list in
  check_int "generic reasoning is not replayed as opaque state" 3 (List.length input);
  check_string "first role" "user" (List.nth input 0 |> member "role" |> to_string);
  check_string
    "function call item"
    "function_call"
    (List.nth input 1 |> member "type" |> to_string);
  check_string
    "function output item"
    "function_call_output"
    (List.nth input 2 |> member "type" |> to_string);
  check_string
    "output call id"
    "call_weather"
    (List.nth input 2 |> member "call_id" |> to_string);
  let tool_json = member "tools" body |> to_list |> only "responses tool" in
  check_string "tool type" "function" (member "type" tool_json |> to_string);
  check_string "tool name" "get_weather" (member "name" tool_json |> to_string);
  check_bool "tool strict" true (Yojson.Safe.Util.to_bool (member "strict" tool_json))
;;

let test_responses_build_request_defaults_tool_strict_to_false () =
  let config =
    Provider_config.make
      ~kind:OpenAI_compat
      ~model_id:"gpt-6.2-sol"
      ~base_url:"https://api.openai.com"
      ~request_path:"/v1/responses"
      ~model_capabilities_override:(require_model_capabilities "gpt-6.2-sol")
      ()
  in
  let non_strict_default_tool =
    `Assoc
      [ "name", `String "keeper_memory_write"
      ; "description", `String "persist durable memory"
      ; ( "input_schema"
        , `Assoc
            [ "type", `String "object"
            ; ( "properties"
              , `Assoc
                  [ ( "tags"
                    , `Assoc
                        [ "type", `String "array"
                        ; "items", `Assoc [ "type", `String "string" ]
                        ; "uniqueItems", `Bool true
                        ] )
                  ] )
            ; "required", `List []
            ; "additionalProperties", `Bool false
            ] )
      ]
  in
  let explicit_strict_true_tool =
    `Assoc
      [ "name", `String "strict_tool"
      ; "description", `String "caller opted into strict"
      ; "input_schema", `Assoc [ "type", `String "object" ]
      ; "strict", `Bool true
      ]
  in
  let explicit_strict_false_tool =
    `Assoc
      [ "name", `String "non_strict_tool"
      ; "description", `String "caller explicitly disabled strict"
      ; "input_schema", `Assoc [ "type", `String "object" ]
      ; "strict", `Bool false
      ]
  in
  let body =
    Responses.build_request
      ~config
      ~messages:[ msg User [ Text "run" ] ]
      ~tools:
        [ non_strict_default_tool
        ; explicit_strict_true_tool
        ; explicit_strict_false_tool
        ]
      ()
    |> Yojson.Safe.from_string
  in
  let tools = member "tools" body |> to_list in
  check_int "three serialized tools" 3 (List.length tools);
  let t0 = List.nth tools 0 in
  let t1 = List.nth tools 1 in
  let t2 = List.nth tools 2 in
  check_string "first tool name" "keeper_memory_write" (member "name" t0 |> to_string);
  check_bool
    "omitted strict defaults to false on Responses wire"
    false
    (Yojson.Safe.Util.to_bool (member "strict" t0));
  check_bool
    "uniqueItems schema keyword is preserved under strict=false"
    true
    (member "parameters" t0
     |> member "properties"
     |> member "tags"
     |> member "uniqueItems"
     |> Yojson.Safe.Util.to_bool);
  check_bool
    "explicit strict=true preserved"
    true
    (Yojson.Safe.Util.to_bool (member "strict" t1));
  check_bool
    "explicit strict=false preserved"
    false
    (Yojson.Safe.Util.to_bool (member "strict" t2));
  (* Chat Completions defaults to non-strict when omitted; keep omitting it there. *)
  let chat_config = { config with request_path = "/v1/chat/completions" } in
  let chat_body =
    Backend_openai.build_request
      ~config:chat_config
      ~messages:[ msg User [ Text "run" ] ]
      ~tools:[ non_strict_default_tool ]
      ()
    |> Yojson.Safe.from_string
  in
  let chat_tool = member "tools" chat_body |> to_list |> only "chat tool" in
  check_bool
    "chat completions still omits unset strict"
    true
    (member "function" chat_tool |> member "strict" = `Null)
;;

let test_responses_build_request_preserves_multiturn_reasoning_tool_order () =
  let raw_reasoning ~id ~encrypted_content ~summary =
    RedactedThinking
      (Yojson.Safe.to_string
         (`Assoc
             [ "id", `String id
             ; "type", `String "reasoning"
             ; "status", `String "completed"
             ; ( "summary"
               , `List
                   [ `Assoc [ "type", `String "summary_text"; "text", `String summary ] ]
               )
             ; "encrypted_content", `String encrypted_content
             ]))
  in
  let tool_call id city =
    ToolUse { id; name = "lookup_weather"; input = `Assoc [ "city", `String city ] }
  in
  let tool_result id content =
    ToolResult
      { tool_use_id = id
      ; content
      ; outcome = Tool_succeeded
      ; json = Some (`Assoc [ "content", `String content ])
      ; content_blocks = None
      }
  in
  let config =
    Provider_config.make
      ~kind:OpenAI_compat
      ~model_id:"gpt-5.5"
      ~base_url:"https://api.openai.com"
      ~request_path:"/v1/responses"
      ~max_tokens:128
      ()
  in
  let messages =
    [ msg User [ Text "User message 1" ]
    ; msg
        Assistant
        [ raw_reasoning ~id:"rs_1_1" ~encrypted_content:"enc_1_1" ~summary:"Thinking 1.1"
        ; tool_call "call_1_1" "Seoul"
        ]
    ; msg Tool [ tool_result "call_1_1" "Tool result 1.1" ]
    ; msg
        Assistant
        [ raw_reasoning ~id:"rs_1_2" ~encrypted_content:"enc_1_2" ~summary:"Thinking 1.2"
        ; tool_call "call_1_2" "Busan"
        ]
    ; msg Tool [ tool_result "call_1_2" "Tool result 1.2" ]
    ; msg
        Assistant
        [ raw_reasoning ~id:"rs_1_3" ~encrypted_content:"enc_1_3" ~summary:"Thinking 1.3"
        ; Text "Answer 1"
        ]
    ; msg User [ Text "User message 2" ]
    ]
    |> stamp_reasoning_history (reasoning_source_for_config config)
  in
  let body = Responses.build_request ~config ~messages () |> Yojson.Safe.from_string in
  Alcotest.(check (list string))
    "include encrypted reasoning"
    [ "reasoning.encrypted_content" ]
    (member "include" body |> to_list |> List.map to_string);
  let input = member "input" body |> to_list in
  let string_field key json =
    match member key json with
    | `String value -> Some value
    | `Assoc _ | `List _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null -> None
  in
  let require_string_field key json =
    match string_field key json with
    | Some value -> value
    | None ->
      Alcotest.failf "expected string field %s in %s" key (Yojson.Safe.to_string json)
  in
  let marker json =
    match string_field "type" json with
    | Some "reasoning" -> "reasoning:" ^ require_string_field "id" json
    | Some "function_call" -> "tool_call:" ^ require_string_field "call_id" json
    | Some "function_call_output" -> "tool_result:" ^ require_string_field "call_id" json
    | Some "message" ->
      let content = member "content" json |> to_list |> only "assistant message part" in
      "assistant:" ^ require_string_field "text" content
    | Some other -> "type:" ^ other
    | None ->
      (match string_field "role" json, string_field "content" json with
       | Some "user", Some text -> "user:" ^ text
       | Some "user", None ->
         let content = member "content" json |> to_list |> only "user message part" in
         "user:" ^ require_string_field "text" content
       | Some role, Some text -> role ^ ":" ^ text
       | Some role, None -> role ^ ":"
       | None, Some text -> "content:" ^ text
       | None, None -> "unknown")
  in
  Alcotest.(check (list string))
    "turn 2.1 input keeps prior reasoning/tool groups in order"
    [ "user:User message 1"
    ; "reasoning:rs_1_1"
    ; "tool_call:call_1_1"
    ; "tool_result:call_1_1"
    ; "reasoning:rs_1_2"
    ; "tool_call:call_1_2"
    ; "tool_result:call_1_2"
    ; "reasoning:rs_1_3"
    ; "assistant:Answer 1"
    ; "user:User message 2"
    ]
    (List.map marker input);
  check_string
    "first encrypted content preserved"
    "enc_1_1"
    (List.nth input 1 |> member "encrypted_content" |> to_string);
  check_string
    "second encrypted content preserved"
    "enc_1_2"
    (List.nth input 4 |> member "encrypted_content" |> to_string);
  check_string
    "third encrypted content preserved"
    "enc_1_3"
    (List.nth input 7 |> member "encrypted_content" |> to_string)
;;

let test_responses_refuses_unreadable_opaque_reasoning () =
  let config =
    Provider_config.make
      ~kind:OpenAI_compat
      ~model_id:"gpt-5.5"
      ~base_url:"https://api.openai.com"
      ~request_path:"/v1/responses"
      ()
  in
  let answer = Text "answer" in
  let answer_then_reasoning : Response_replay.t =
    [ { kind = Message Absent; content_count = 1 }
    ; { kind = Reasoning; content_count = 1 }
    ]
  in
  List.iter
    (fun (label, content, metadata) ->
       let messages =
         [ msg User [ Text "ask" ]; msg Assistant content; msg User [ Text "again" ] ]
         |> stamp_reasoning_history (reasoning_source_for_config config)
         |> List.map (fun (message : message) ->
           match message.role with
           | Assistant -> { message with metadata = metadata @ message.metadata }
           | User | System | Tool -> message)
       in
       match Responses.build_request ~config ~messages () with
       | _ -> Alcotest.failf "%s: the request was built" label
       | exception Invalid_argument reason ->
         check_string
           label
           "Backend_openai_responses.build_request: malformed opaque reasoning at history \
            index 1"
           reason)
    [ "not JSON", [ RedactedThinking "opaque"; answer ], []
    ; "another kind of item", [ RedactedThinking {|{"type":"message"}|}; answer ], []
    ; ( "a last item the request would leave out"
      , [ answer; RedactedThinking "opaque" ]
      , [ Response_replay.metadata answer_then_reasoning ] )
    ]
;;

let test_responses_build_request_includes_previous_response_id () =
  let config =
    Provider_config.make
      ~kind:OpenAI_compat
      ~model_id:"gpt-5.5"
      ~base_url:"https://api.openai.com"
      ~request_path:"/v1/responses"
      ~previous_response_id:"resp_previous_123"
      ~max_tokens:128
      ()
  in
  let body =
    Responses.build_request ~config ~messages:[ msg User [ Text "continue" ] ] ()
    |> Yojson.Safe.from_string
  in
  check_string
    "previous_response_id"
    "resp_previous_123"
    (member "previous_response_id" body |> to_string);
  check_int "manual input still present" 1 (member "input" body |> to_list |> List.length)
;;

let test_responses_build_request_uses_text_format_json_schema () =
  let schema =
    `Assoc
      [ "title", `String "Weather Answer"
      ; "type", `String "object"
      ; ( "properties"
        , `Assoc
            [ "city", `Assoc [ "type", `String "string" ]
            ; "temp_c", `Assoc [ "type", `String "number" ]
            ] )
      ; "required", `List [ `String "city"; `String "temp_c" ]
      ; "additionalProperties", `Bool false
      ]
  in
  let config =
    Provider_config.make
      ~kind:OpenAI_compat
      ~model_id:"gpt-5.5"
      ~base_url:"https://api.openai.com"
      ~request_path:"/v1/responses"
      ~response_format:(Types.JsonSchema (Types.Raw_schema schema))
      ~max_tokens:128
      ()
  in
  let body =
    Responses.build_request ~config ~messages:[ msg User [ Text "weather?" ] ] ()
    |> Yojson.Safe.from_string
  in
  let format = member "text" body |> member "format" in
  check_string "format type" "json_schema" (member "type" format |> to_string);
  check_string "format name" "weather_answer" (member "name" format |> to_string);
  check_bool "format strict" true (Yojson.Safe.Util.to_bool (member "strict" format));
  Alcotest.(check bool) "format schema" true (member "schema" format = schema)
;;

let test_responses_build_request_uses_text_format_json_object () =
  let config =
    Provider_config.make
      ~kind:OpenAI_compat
      ~model_id:"gpt-5.5"
      ~base_url:"https://api.openai.com"
      ~request_path:"/v1/responses"
      ~response_format:Types.JsonMode
      ~max_tokens:128
      ()
  in
  let body =
    Responses.build_request ~config ~messages:[ msg User [ Text "json please" ] ] ()
    |> Yojson.Safe.from_string
  in
  check_string
    "format type"
    "json_object"
    (member "text" body |> member "format" |> member "type" |> to_string)
;;

(* Regression: the Responses builder shares the Chat builder's max-token
   resolution policy, so an over-cap caller value is clamped WITH the
   one-shot capability-drop WARN — not silently. The unique model_id keeps
   the process-wide WARN dedup table from suppressing the assertion. *)
let test_responses_build_request_warns_on_max_tokens_clamp () =
  let model_id = "codec-responses-clamp-warn" in
  let config =
    Provider_config.make
      ~kind:OpenAI_compat
      ~model_id
      ~base_url:"https://api.openai.com"
      ~request_path:"/v1/responses"
      ~max_tokens:4096
      ~model_capabilities_override:
        { Capabilities.default_capabilities with
          Capabilities.max_output_tokens = Some 64
        }
      ()
  in
  let drops = ref [] in
  let previous_metrics = Metrics.get_global () in
  Fun.protect
    ~finally:(fun () -> Metrics.set_global previous_metrics)
    (fun () ->
       Metrics.set_global
         { Metrics.noop with
           on_capability_drop =
             (fun ~model_id ~field -> drops := (model_id, field) :: !drops)
         };
       let body =
         Responses.build_request ~config ~messages:[ msg User [ Text "hi" ] ] ()
         |> Yojson.Safe.from_string
       in
       check_int
         "max_output_tokens clamped to capability ceiling"
         64
         (member "max_output_tokens" body |> to_int));
  match !drops with
  | [ (dropped_model, field) ] ->
    check_string "clamp warn model" model_id dropped_model;
    check_string "clamp warn field" "max_tokens:clamp" field
  | drops ->
    Alcotest.failf "expected exactly one capability-drop warn, got %d" (List.length drops)
;;

(* Regression: dialect-suppressed sampling params are dropped WITH the
   one-shot WARN in the Responses builder, matching the Chat builder. The
   [Thinking_object] capability resolves to a dialect that ignores
   [temperature] while thinking is enabled. *)
let test_responses_build_request_warns_on_dialect_suppressed_sampling () =
  let model_id = "codec-responses-sampling-warn" in
  let config =
    Provider_config.make
      ~kind:OpenAI_compat
      ~model_id
      ~base_url:"https://api.openai.com"
      ~request_path:"/v1/responses"
      ~max_tokens:128
      ~temperature:0.7
      ~enable_thinking:true
      ~model_capabilities_override:
        { Capabilities.default_capabilities with
          Capabilities.thinking_control_format = Capabilities.Thinking_object
        }
      ()
  in
  let warns = ref [] in
  let body =
    Diag.with_sink
      (fun level ~ctx message ->
         match level with
         | Diag.Warn -> warns := (ctx, message) :: !warns
         | Diag.Debug | Diag.Info | Diag.Error -> ())
      (fun () ->
         Responses.build_request ~config ~messages:[ msg User [ Text "hi" ] ] ()
         |> Yojson.Safe.from_string)
  in
  check_bool "temperature dropped from body" true (member "temperature" body = `Null);
  match !warns with
  | [ (ctx, _) ] -> check_string "sampling-drop warn ctx" "backend_openai" ctx
  | warns ->
    Alcotest.failf "expected exactly one sampling-drop warn, got %d" (List.length warns)
;;

(* Regression: the Responses builder routes advisory [Auto] tool_choice
   through the same capability gate as the Chat builder. *)
let test_responses_tool_choice_respects_capability_gate () =
  let make_config ~supports =
    Provider_config.make
      ~kind:OpenAI_compat
      ~model_id:"codec-responses-tool-choice-gate"
      ~base_url:"https://api.openai.com"
      ~request_path:"/v1/responses"
      ~max_tokens:128
      ~tool_choice:Auto
      ~model_capabilities_override:
        { Capabilities.default_capabilities with supports_tool_choice = supports }
      ()
  in
  let responses_body ~supports =
    Responses.build_request
      ~config:(make_config ~supports)
      ~messages:[ msg User [ Text "weather?" ] ]
      ()
    |> Yojson.Safe.from_string
  in
  check_bool
    "responses omits auto tool_choice when gate denies"
    true
    (member "tool_choice" (responses_body ~supports:false) = `Null);
  check_string
    "responses emits auto tool_choice when gate allows"
    "auto"
    (member "tool_choice" (responses_body ~supports:true) |> to_string);
  (* Parity: the Chat builder resolves the same gate to the same decision. *)
  let chat_body ~supports =
    Backend_openai.build_request
      ~config:(make_config ~supports)
      ~messages:[ msg User [ Text "weather?" ] ]
      ()
    |> Yojson.Safe.from_string
  in
  check_bool
    "chat omits auto tool_choice when gate denies"
    true
    (member "tool_choice" (chat_body ~supports:false) = `Null);
  check_string
    "chat emits auto tool_choice when gate allows"
    "auto"
    (member "tool_choice" (chat_body ~supports:true) |> to_string)
;;

(* The chat-completions function schema refuses oneOf/anyOf/allOf/enum/const/not
   at the top level and answers 400 for the whole request, so masc's Execute
   schema -- which carries a top-level oneOf for "argv or command, not both" --
   took every openai lane down with it: 2,525 failures in six hours on
   2026-09-07, two keepers at 204 and 207 consecutive.

   The keyword is dropped only where it is refused. Nested uses are legal and
   must survive, and the exclusivity itself is not lost: the runtime refuses a
   call naming both (keeper_tool_execute_typed_input.ml) and one naming
   neither. *)
let test_top_level_unsupported_keywords_are_dropped () =
  let schema =
    `Assoc
      [ "type", `String "object"
      ; ( "properties"
        , `Assoc
            [ "argv", `Assoc [ "type", `String "array" ]
            ; "command", `Assoc [ "type", `String "string" ]
            ; ( "shell"
              , `Assoc
                  [ "type", `String "string"
                  ; "enum", `List [ `String "sh"; `String "bash" ]
                  ] )
            ] )
      ; ( "oneOf"
        , `List
            [ `Assoc [ "required", `List [ `String "argv" ] ]
            ; `Assoc [ "required", `List [ `String "command" ] ]
            ] )
      ]
  in
  let params =
    Serialize.build_openai_tool_json
      (`Assoc
          [ "name", `String "Execute"
          ; "description", `String "d"
          ; "input_schema", schema
          ])
    |> member "function"
    |> member "parameters"
  in
  (match params with
   | `Assoc fields ->
     List.iter
       (fun key ->
         Alcotest.(check bool)
           (Printf.sprintf "top-level %s is gone" key)
           false
           (List.mem_assoc key fields))
       [ "oneOf"; "anyOf"; "allOf"; "enum"; "const"; "not" ]
   | _ -> Alcotest.fail "parameters must stay an object");
  check_string
    "the schema is otherwise untouched"
    "object"
    (params |> member "type" |> to_string);
  check_bool
    "command property remains in the function schema"
    true
    ((params |> member "properties" |> member "command") <> `Null);
  (* Nested enum is legal on this wire and carries the shell ladder. Dropping
     it would silently widen what the model may pass. *)
  check_string
    "a nested enum survives"
    "sh"
    (params
     |> member "properties"
     |> member "shell"
     |> member "enum"
     |> to_list
     |> List.hd
     |> to_string)
;;

(* Exercise the serialized request: Yojson's member lookup alone hides a
   second description field, while the provider rejects the entire body. *)
let test_conformant_tool_description_is_unique_on_wire () =
  let rec check_unique path = function
    | `Assoc fields ->
      let names = List.map fst fields in
      check_int (path ^ " unique object keys")
        (List.length names) (List.length (List.sort_uniq String.compare names));
      List.iter (fun (name, value) -> check_unique (path ^ "." ^ name) value) fields
    | `List values -> List.iteri (fun index value ->
        check_unique (Printf.sprintf "%s[%d]" path index) value) values
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ -> ()
    | `Tuple _ | `Variant _ -> Alcotest.fail "request contains non-JSON data"
  in
  let shell description =
    `Assoc ([ "type", `String "string"
            ; "enum", `List [ `String "sh"; `String "bash" ]
            ; "default", `String "sh" ] @ description)
  in
  let cases =
    [ "existing", [ "description", `String "Which shell runs command." ],
      "Which shell runs command.; one of: sh | bash"
    ; "empty", [ "description", `String "" ], "one of: sh | bash"
    ; "absent", [], "one of: sh | bash" ]
  in
  List.iter (fun (name, description, expected) ->
    let config =
      Provider_config.make
        ~kind:OpenAI_compat ~model_id:"codec-conformant-description"
        ~base_url:"https://codec.test" ~request_path:"/v1/chat/completions"
        ~max_tokens:128
        ~model_capabilities_override:
          { Capabilities.default_capabilities with
            tool_schema_conformance = Capabilities.Conformant_subset_required }
        ()
    in
    let tool = `Assoc
      [ "name", `String "Execute"; "description", `String "Run a command."
      ; "input_schema", `Assoc
          [ "type", `String "object"
          ; "properties", `Assoc
              [ "shell", shell description
              ; "shells", `Assoc
                  [ "type", `String "array"; "items", shell description ] ] ] ]
    in
    let body = Backend_openai_request.build_request ~config
        ~messages:[msg User [Text "run the command"]] ~tools:[tool] ()
      |> Yojson.Safe.from_string in
    check_unique name body;
    let parameters = body |> member "tools" |> to_list |> List.hd
      |> member "function" |> member "parameters" in
    let properties = member "properties" parameters in
    List.iter (fun schema ->
      check_string "description preserves instruction and vocabulary"
        expected (schema |> member "description" |> to_string);
      check_string "default remains sh" "sh" (schema |> member "default" |> to_string);
      check_bool "enum projected to vocabulary" true (member "enum" schema = `Null))
      [member "shell" properties; properties |> member "shells" |> member "items"])
    cases
;;

let test_conformant_request_drops_combinator_type_information () =
  List.iter (fun keyword ->
    let variants = `List
      [ `Assoc [ "type", `String "string" ]
      ; `Assoc [ "type", `String "null" ] ] in
    let combined = `Assoc [ keyword, variants ] in
    let tool = `Assoc
      [ "name", `String "combined"; "description", `String "Schema projection."
      ; "input_schema", `Assoc
          [ "type", `String "object"
          ; "properties", `Assoc
              [ "value", combined
              ; "annotated", `Assoc
                  [ "type", `String "string"; "description", `String "Keep siblings."
                  ; keyword, variants ]
              ; "values", `Assoc
                  [ "type", `String "array"; "items", combined ] ] ] ] in
    let parameters conformance =
      let config = Provider_config.make
          ~kind:OpenAI_compat ~model_id:"codec-combinator-projection"
          ~base_url:"https://codec.test" ~request_path:"/v1/chat/completions"
          ~max_tokens:128
          ~model_capabilities_override:
            { Capabilities.default_capabilities with
              tool_schema_conformance = conformance }
          () in
      Backend_openai_request.build_request ~config
        ~messages:[msg User [Text "use the tool"]] ~tools:[tool] ()
      |> Yojson.Safe.from_string |> member "tools" |> to_list |> List.hd
      |> member "function" |> member "parameters" |> member "properties"
    in
    let rich = parameters Capabilities.default_capabilities.tool_schema_conformance in
    check_bool (keyword ^ " rich property retains variants") true
      (member keyword (member "value" rich) = variants);
    check_bool (keyword ^ " rich items retain variants") true
      (member keyword (member "items" (member "values" rich)) = variants);
    let projected = parameters Capabilities.Conformant_subset_required in
    check_bool (keyword ^ " sole constraint becomes an empty schema") true
      (member "value" projected = `Assoc []);
    check_bool (keyword ^ " nested items become an empty schema") true
      (member "items" (member "values" projected) = `Assoc []);
    let annotated = member "annotated" projected in
    check_bool (keyword ^ " removed alongside sibling fields") true
      (member keyword annotated = `Null);
    check_string "sibling type remains" "string"
      (member "type" annotated |> to_string);
    check_string "sibling description remains" "Keep siblings."
      (member "description" annotated |> to_string))
    ["oneOf"; "anyOf"; "allOf"]
;;

let test_responses_prompt_cache_retention_store_and_truncation () =
  let messages = [ msg User [ Text "hello" ] ] in
  (* Legacy pre-5.6 model (gpt-5.5, supports_explicit_cache_opt_out = false)
     cleanly emits prompt_cache_retention ("in_memory" | "24h"), store, and
     truncation with no conflicting prompt_cache_options. *)
  let legacy_default_cfg =
    Provider_config.make
      ~kind:OpenAI_compat
      ~provider_id:"openai-responses"
      ~model_id:"gpt-5.5"
      ~base_url:"https://api.openai.com/v1"
      ~request_path:"/responses"
      ()
  in
  let default_json =
    Responses.build_request ~config:legacy_default_cfg ~messages () |> Yojson.Safe.from_string
  in
  check_bool "omitted prompt_cache_retention absent" true
    (member "prompt_cache_retention" default_json = `Null);
  check_bool "omitted store absent" true (member "store" default_json = `Null);
  check_bool "omitted truncation absent" true (member "truncation" default_json = `Null);
  let stateless_cfg =
    Provider_config.make
      ~kind:OpenAI_compat
      ~provider_id:"openai-responses"
      ~model_id:"gpt-5.5"
      ~base_url:"https://api.openai.com/v1"
      ~request_path:"/responses"
      ~prompt_cache_retention:Provider_config.Prompt_cache_in_memory
      ~store:false
      ~truncation:Provider_config.Truncation_disabled
      ()
  in
  let stateless_json =
    Responses.build_request ~config:stateless_cfg ~messages () |> Yojson.Safe.from_string
  in
  check_string "in_memory retention serialized on gpt-5.5" "in_memory"
    (member "prompt_cache_retention" stateless_json |> to_string);
  check_bool "legacy gpt-5.5 emits no conflicting prompt_cache_options" true
    (member "prompt_cache_options" stateless_json = `Null);
  check_bool "store=false serialized" false
    (Yojson.Safe.Util.(member "store" stateless_json |> to_bool));
  check_string "truncation=disabled serialized" "disabled"
    (member "truncation" stateless_json |> to_string);
  let extended_cfg =
    Provider_config.make
      ~kind:OpenAI_compat
      ~provider_id:"openai-responses"
      ~model_id:"gpt-5.5"
      ~base_url:"https://api.openai.com/v1"
      ~request_path:"/responses"
      ~prompt_cache_retention:Provider_config.Prompt_cache_24h
      ~store:true
      ~truncation:Provider_config.Truncation_auto
      ()
  in
  let extended_json =
    Responses.build_request ~config:extended_cfg ~messages () |> Yojson.Safe.from_string
  in
  check_string "24h retention serialized on gpt-5.5" "24h"
    (member "prompt_cache_retention" extended_json |> to_string);
  check_bool "store=true serialized" true
    (Yojson.Safe.Util.(member "store" extended_json |> to_bool));
  check_string "truncation=auto serialized" "auto"
    (member "truncation" extended_json |> to_string);
  (* GPT-5.6+ / GPT-6 models (supports_explicit_cache_opt_out = true) use
     prompt_cache_options and must refuse legacy prompt_cache_retention
     fail-closed, while still accepting store and truncation. *)
  let gpt6_store_cfg =
    Provider_config.make
      ~kind:OpenAI_compat
      ~provider_id:"openai-responses"
      ~model_id:"gpt-6-sol"
      ~base_url:"https://api.openai.com/v1"
      ~request_path:"/responses"
      ~store:false
      ~truncation:Provider_config.Truncation_disabled
      ()
  in
  let gpt6_json =
    Responses.build_request ~config:gpt6_store_cfg ~messages () |> Yojson.Safe.from_string
  in
  check_bool "gpt-6-sol accepts store=false" false
    (Yojson.Safe.Util.(member "store" gpt6_json |> to_bool));
  check_string "gpt-6-sol accepts truncation=disabled" "disabled"
    (member "truncation" gpt6_json |> to_string);
  List.iter
    (fun retention ->
       let cfg =
         Provider_config.make
           ~kind:OpenAI_compat
           ~provider_id:"openai-responses"
           ~model_id:"gpt-6-sol"
           ~base_url:"https://api.openai.com/v1"
           ~request_path:"/responses"
           ~prompt_cache_retention:retention
           ()
       in
       expect_invalid_arg
         ("gpt-6-sol rejects legacy prompt_cache_retention="
          ^ Provider_config.prompt_cache_retention_to_string retention)
         (fun () -> Responses.build_request ~config:cfg ~messages ()))
    [ Provider_config.Prompt_cache_in_memory; Provider_config.Prompt_cache_24h ];
  check_bool "responses_truncation_of_string roundtrip" true
    (Provider_config.responses_truncation_of_string "auto"
     = Some Provider_config.Truncation_auto
     && Provider_config.responses_truncation_of_string "disabled"
        = Some Provider_config.Truncation_disabled
     && Provider_config.responses_truncation_of_string "truncate" = None)
;;

let suites =
  [ ( "responses"
    , [ Alcotest.test_case
            "parse reasoning and function_call items"
            `Quick
            test_responses_parse_reasoning_and_function_call
      ; Alcotest.test_case
            "ignores hosted tool item and preserves message"
            `Quick
            test_responses_ignores_hosted_tool_item_and_preserves_message
      ; Alcotest.test_case
            "rejects function_call missing call_id"
            `Quick
            test_responses_rejects_function_call_missing_call_id
      ; Alcotest.test_case
            "keeps function_call non-object arguments unreadable"
            `Quick
            test_responses_keeps_function_call_non_object_arguments_unreadable
      ; Alcotest.test_case
            "keeps function_call malformed arguments unreadable"
            `Quick
            test_responses_keeps_function_call_malformed_arguments_unreadable
      ; Alcotest.test_case
            "incomplete status wins over function_call (#2048)"
            `Quick
            test_responses_incomplete_status_wins_over_function_call
      ; Alcotest.test_case
            "completed response discards only the unfinished call"
            `Quick
            test_responses_completed_with_unfinished_call
      ; Alcotest.test_case
            "stop reason status table SSOT"
            `Quick
            test_responses_stop_reason_ssot_status_table
      ; Alcotest.test_case
            "original lifecycle survives stop reason projection"
            `Quick
            test_responses_lifecycle_is_distinct_from_stop_reason
      ; Alcotest.test_case
            "sync OpenAI cache write breakdown"
            `Quick
            test_sync_openai_cache_write_breakdown
      ; Alcotest.test_case "cache lifetime rejection survives decoding" `Quick test_cache_write_rejected_sibling
      ; Alcotest.test_case
            "parse cache_write_tokens and reasoning_tokens"
            `Quick
            test_responses_parse_cache_write_and_reasoning_tokens
      ; Alcotest.test_case
            "preserve encrypted reasoning item for replay"
            `Quick
            test_responses_preserves_encrypted_reasoning_item_for_replay
      ; Alcotest.test_case
            "build request round-trips tool result items"
            `Quick
            test_responses_build_request_round_trips_tool_result_items
      ; Alcotest.test_case
            "build request defaults omitted tool strict to false"
            `Quick
            test_responses_build_request_defaults_tool_strict_to_false
      ; Alcotest.test_case
            "build request preserves multiturn reasoning/tool order"
            `Quick
            test_responses_build_request_preserves_multiturn_reasoning_tool_order
      ; Alcotest.test_case
            "build request previous_response_id"
            `Quick
            test_responses_build_request_includes_previous_response_id
      ; Alcotest.test_case
            "build request text.format json_schema"
            `Quick
            test_responses_build_request_uses_text_format_json_schema
      ; Alcotest.test_case
            "build request text.format json_object"
            `Quick
            test_responses_build_request_uses_text_format_json_object
      ; Alcotest.test_case
            "build request refuses unreadable opaque reasoning"
            `Quick
            test_responses_refuses_unreadable_opaque_reasoning
      ; Alcotest.test_case
            "build request warns on max_tokens clamp"
            `Quick
            test_responses_build_request_warns_on_max_tokens_clamp
      ; Alcotest.test_case
            "build request warns on dialect-suppressed sampling"
            `Quick
            test_responses_build_request_warns_on_dialect_suppressed_sampling
      ; Alcotest.test_case
            "tool_choice respects capability gate"
            `Quick
            test_responses_tool_choice_respects_capability_gate
      ; Alcotest.test_case
            "conformant request has unique descriptions at every depth"
            `Quick
            test_conformant_tool_description_is_unique_on_wire
      ; Alcotest.test_case
            "conformant request drops combinator-only type information"
            `Quick
            test_conformant_request_drops_combinator_type_information
      ; Alcotest.test_case
            "top-level unsupported schema keywords are dropped"
            `Quick
            test_top_level_unsupported_keywords_are_dropped
      ; Alcotest.test_case
            "build request emits prompt_cache_retention, store, and truncation"
            `Quick
            test_responses_prompt_cache_retention_store_and_truncation
      ] )
  ]
