open Llm_provider
open Types
open Test_backend_openai_codec_fixture

module Parse = Backend_openai_parse

module Serialize = Backend_openai_serialize

(* Local substring search: this suite links no shared string util. *)
let contains ~needle haystack =
  let nl = String.length needle
  and hl = String.length haystack in
  let rec at i = i + nl <= hl && (String.sub haystack i nl = needle || at (i + 1)) in
  nl = 0 || at 0
;;

let test_parse_reasoning_content_and_tool_calls_coexist () =
  (* 2025-2026 providers (DeepSeek, Kimi, Qwen, MiMo) return reasoning_content
     alongside tool_calls. Both must survive parsing into [content]: the
     reasoning as a Thinking block and the call as a ToolUse block. *)
  let json =
    response_json
      ~content:(`String "")
      ~finish_reason:"tool_calls"
      ~message_fields:
        [ "reasoning_content", `String "think step by step"
        ; ( "tool_calls"
          , `List
              [ `Assoc
                  [ "id", `String "call-1"
                  ; "type", `String "function"
                  ; ( "function"
                    , `Assoc
                        [ "name", `String "search"; "arguments", `String {|{"q":"x"}|} ] )
                  ]
              ] )
        ]
      ()
  in
  let response = parse_ok json in
  let has_thinking =
    List.exists
      (function
        | Llm_provider.Types.Thinking { content; _ } -> content = "think step by step"
        | _ -> false)
      response.content
  in
  let has_tool =
    List.exists
      (function
        | Llm_provider.Types.ToolUse { name; _ } -> name = "search"
        | _ -> false)
      response.content
  in
  check_bool "reasoning_content -> Thinking" true has_thinking;
  check_bool "tool_calls -> ToolUse" true has_tool;
  check_bool "stop_reason is StopToolUse" true (response.stop_reason = StopToolUse)
;;

let test_non_executable_wire_admission_omits_resultless_tool_calls () =
  let call =
    `Assoc
      [ "id", `String "search-call"
      ; "type", `String "function"
      ; "function", `Assoc
          [ "name", `String "search"
          ; "arguments", `String {|{"query":"masc"}|}
          ]
      ]
  in
  let response =
    match
      Parse.parse_openai_response_result_json
        (response_json ~content:(`String "partial answer") ~finish_reason:"length"
           ~message_fields:[ "tool_calls", `List [ call ] ] ())
    with
    | Ok response -> response
    | Error error -> Alcotest.fail (Parse.parse_error_to_string error)
  in
  check_bool "wire length becomes MaxTokens" true (response.stop_reason = MaxTokens);
  let search_tool =
    Agent_core.Tool.create ~name:"search" ~description:"search fixture" ~parameters:[]
      (fun _ -> Ok { Agent_core.Types.content = "not executed"; content_blocks = None; _meta = None })
  in
  let admit stop_reason =
    Agent_core.Agent_tools.admit_tool_use_names ~stop_reason
      ~unreadable_tool_uses:response.unreadable_tool_uses
      (Agent_core.Agent_tools.build_index [ search_tool ]) response.content
  in
  let admission = admit response.stop_reason in
  check_int "non-executable wire response has no source inventory" 0
    admission.tool_source_map.source_tool_use_count;
  check_bool "text survives canonical admission" true
    (List.exists (function Text "partial answer" -> true | _ -> false) admission.admitted);
  check_bool "non-executable ToolUse is removed" false
    (List.exists (function ToolUse _ -> true | _ -> false) admission.admitted);
  let message = msg Assistant admission.admitted in
  let wire = Serialize.openai_messages_of_message message in
  check_bool "next OpenAI request has no result-less tool_calls" true
    (List.for_all
       (function `Assoc fields -> List.assoc_opt "tool_calls" fields = None | _ -> false)
       wire);
  check_int "executable control still serializes its call" 1
    (List.length (Serialize.tool_calls_to_openai_json (admit StopToolUse).admitted))
;;

let test_parse_reasoning_details_and_tool_calls_coexist () =
  (* MiniMax-M3 reasoning_split mode documents structured reasoning_details on
     tool-call turns. Preserve that message shape for replay rather than
     flattening it into generic reasoning_content text. *)
  let json =
    response_json
      ~content:(`String "")
      ~finish_reason:"tool_calls"
      ~message_fields:
        [ "reasoning_content", `String "use weather tool"
        ; ( "reasoning_details"
          , `List
              [ `Assoc
                  [ "type", `String "reasoning.text"
                  ; "id", `String "reasoning-text-1"
                  ; "format", `String "MiniMax-response-v1"
                  ; "index", `Int 0
                  ; "text", `String "use weather tool"
                  ]
              ; `Assoc
                  [ "type", `String "reasoning.text"
                  ; "id", `String "reasoning-text-2"
                  ; "format", `String "MiniMax-response-v1"
                  ; "index", `Int 1
                  ; "text", `String "  "
                  ]
              ] )
        ; ( "tool_calls"
          , `List
              [ `Assoc
                  [ "id", `String "call-1"
                  ; "type", `String "function"
                  ; ( "function"
                    , `Assoc
                        [ "name", `String "get_weather"
                        ; "arguments", `String {|{"location":"San Francisco, US"}|}
                        ] )
                  ]
              ] )
        ]
      ()
  in
  let response = parse_ok json in
  let has_visible_text =
    List.exists
      (function
        | Llm_provider.Types.Text s -> not (Api_common.string_is_blank s)
        | _ -> false)
      response.content
  in
  let has_flat_thinking =
    List.exists
      (function
        | Llm_provider.Types.Thinking _ -> true
        | _ -> false)
      response.content
  in
  let reasoning_content, details =
    match response.content with
    | Llm_provider.Types.ReasoningDetails { reasoning_content; details } :: ToolUse { name; _ } :: _
      when name = "get_weather" -> reasoning_content, details
    | _ -> Alcotest.fail "expected [ReasoningDetails; ToolUse]"
  in
  let has_tool =
    List.exists
      (function
        | Llm_provider.Types.ToolUse { name; _ } -> name = "get_weather"
        | _ -> false)
      response.content
  in
  Alcotest.(check (option string))
    "reasoning_content preserved"
    (Some "use weather tool")
    reasoning_content;
  check_bool "reasoning_details block count" true (List.length details = 2);
  check_string
    "reasoning_details raw id preserved"
    "reasoning-text-1"
    (member "id" (List.hd details).raw |> to_string);
  check_string
    "reasoning_details text captured"
    "use weather tool"
    (Option.value ~default:"" (List.hd details).text);
  check_bool "reasoning_details does not leak as visible text" false has_visible_text;
  check_bool "reasoning_details are not flattened to Thinking" false has_flat_thinking;
  check_bool "tool_calls -> ToolUse" true has_tool;
  check_bool "stop_reason is StopToolUse" true (response.stop_reason = StopToolUse);
  let minimax_dialect =
    { Reasoning_dialect.default with
      replay_policy = All_assistant_messages
    ; output_wire = Reasoning_split
    }
  in
  let replay =
    render_single_dialect_message minimax_dialect (msg Assistant response.content)
    |> only "assistant replay"
  in
  let replay_details = member "reasoning_details" replay |> as_list "reasoning_details" in
  check_int "replay preserves reasoning_details entries" 2 (List.length replay_details);
  check_string
    "reasoning_content preserved on replay"
    "use weather tool"
    (member "reasoning_content" replay |> to_string);
  let first_detail = List.hd replay_details in
  check_string
    "reasoning_details replay id"
    "reasoning-text-1"
    (member "id" first_detail |> to_string);
  check_string
    "reasoning_details replay format"
    "MiniMax-response-v1"
    (member "format" first_detail |> to_string);
  check_int "reasoning_details replay index" 0 (member "index" first_detail |> to_int);
  check_string
    "reasoning_details replay text"
    "use weather tool"
    (member "text" first_detail |> to_string);
  check_bool
    "reasoning_details text still absent from visible content on replay"
    true
    (match member "content" replay with
     | `Null -> true
     | `String s -> Api_common.string_is_blank s
     | _ -> false)
;;

let test_deepseek_direct_low_by_model () =
  let entry =
    match Catalog_snapshot.find (Catalog_snapshot.current ()) "deepseek" with
    | Some entry -> entry
    | None -> Alcotest.fail "direct DeepSeek provider is absent"
  in
  let config model_id =
    Provider_config.make ~kind:entry.kind ~provider_id:entry.id ~model_id
      ~base_url:entry.base_url ~request_path:entry.request_path
      ~max_tokens:128 ~enable_thinking:true ~reasoning_effort:Reasoning_effort.Low ()
  in
  let messages = [msg User [Text "Compare the receipts"]] in
  let request ~stream config =
    Complete_common.serialize_http_request ~stream ~config ~messages ~tools:[]
  in
  let current = config "deepseek-flash" in
  check_bool "direct Flash admits low" true (Result.is_ok (Complete_common.validate_all current));
  List.iter
    (fun stream ->
      match request ~stream current with
      | Error _ -> Alcotest.fail "direct Flash rejected low during serialization"
      | Ok request ->
        let body = Yojson.Safe.from_string request.Complete_common.body in
        check_string "direct Flash sends low" "low"
          Yojson.Safe.Util.(member "reasoning_effort" body |> to_string);
        check_string "explicit thinking stays enabled" "enabled"
          Yojson.Safe.Util.(member "thinking" body |> member "type" |> to_string))
    [false; true];
  let with_toggle enable_thinking =
    match request ~stream:false { current with enable_thinking } with
    | Ok request -> Yojson.Safe.from_string request.Complete_common.body
    | Error _ -> Alcotest.fail "could not serialize the direct Flash thinking toggle"
  in
  let implicit = with_toggle None in
  check_string "explicit effort survives an absent toggle" "low"
    Yojson.Safe.Util.(member "reasoning_effort" implicit |> to_string);
  check_bool "the omitted toggle stays absent" true
    (Yojson.Safe.Util.member "thinking" implicit = `Null);
  let disabled = with_toggle (Some false) in
  check_string "explicit disable wins" "disabled"
    Yojson.Safe.Util.(member "thinking" disabled |> member "type" |> to_string);
  check_bool "disabled thinking omits effort" true
    (Yojson.Safe.Util.member "reasoning_effort" disabled = `Null);
  let legacy = config "deepseek-v4-flash" in
  check_bool "V4 Flash still rejects low at admission" true
    (Result.is_error (Complete_common.validate_all legacy));
  check_bool "V4 Flash still rejects low at serialization" true
    (Result.is_error (request ~stream:false legacy))
;;

(* #27924: exercise the shipped declared provider and each exact native row.
   No capability override may bypass production resolution. These are offline
   codec fixtures, not evidence of provider HTTP acceptance or Ollama behavior. *)
(* #27924: the shipped native Chat binding must transmit M3.1's depth
   control through the same final serializer as a completion request. *)
let test_minimax_m31_native_effort () =
  let entry = match Catalog_snapshot.find (Catalog_snapshot.current ()) "minimax" with
    | Some entry -> entry
    | None -> Alcotest.fail "native MiniMax provider is absent" in
  let config = Provider_config.make ~kind:entry.kind ~provider_id:entry.id
      ~model_id:"MiniMax-M3.1-Flash" ~base_url:entry.base_url
      ~request_path:entry.request_path ~max_tokens:128 () in
  let accepted = [Reasoning_effort.Low;Medium;High;XHigh;Max] in
  let caps = match Provider_config.capabilities_for_config_model config with
    | Some caps -> caps | None -> Alcotest.fail "native M3.1 model is absent" in
  let dialect = Reasoning_dialect.of_capabilities caps in
  (match Reasoning_dialect.request_control_fields Chat_completions dialect
      ~enable_thinking:(Some true) ~preserve_thinking:None ~reasoning_effort:None () with
   | Ok {explicit_enable_receipt=Explicit_enable_satisfied_by_default;_} -> ()
   | Ok _ | Error _ -> Alcotest.fail "omitted depth lacks a declared default-on receipt");
  let ordinary = {config with enable_thinking=Some true;
    model_capabilities_override=Some {caps with thinking_control_format=Capabilities.Reasoning_effort}} in
  check_bool "ordinary categorical effort still requires an explicit depth" true
    (Result.is_error (Complete_common.validate_all ordinary));
  let messages = [msg User [Text "Compare the receipts"]] in
  let request stream config =
    check_bool "native request passes full public admission" true
      (Result.is_ok (Complete_common.validate_all config));
    match Complete_common.serialize_http_request ~stream ~config ~messages ~tools:[] with
    | Ok request -> Yojson.Safe.from_string request.Complete_common.body
    | Error _ -> Alcotest.fail "native M3.1 effort rejected by final request serializer" in
  List.iter (fun stream ->
    List.iter (fun effort ->
      let selected = {config with Provider_config.reasoning_effort=Some effort} in
      check_bool "documented effort admitted through native catalog" true
        (Result.is_ok (Provider_config.validate_reasoning_effort_request_typed selected));
      List.iter (fun enable_thinking ->
        let body = request stream {selected with enable_thinking} in
        check_string "native Chat transmits the requested effort"
          (Reasoning_effort.to_string effort)
          Yojson.Safe.Util.(member "reasoning_effort" body |> to_string);
        check_bool "no competing thinking object" true
          (Yojson.Safe.Util.member "thinking" body = `Null)) [None;Some true]) accepted;
    List.iter (fun enable_thinking ->
      let body = request stream {config with enable_thinking} in
      check_bool "omission preserves the provider's default depth" true
        (Yojson.Safe.Util.member "reasoning_effort" body = `Null)) [None;Some true]) [false;true];
  List.iter (fun effort ->
    let selected = {config with Provider_config.reasoning_effort=Some effort} in
    (match Provider_config.validate_reasoning_effort_request_typed selected with
     | Error (Provider_config.Unsupported_reasoning_effort {accepted=ladder;_}) ->
       check_bool "rejection retains the documented ladder" true (ladder=accepted)
     | Ok () | Error _ -> Alcotest.fail "unsupported native depth lacks typed ladder rejection");
    check_bool "unsupported depth fails public admission" true
      (Result.is_error (Complete_common.validate_all selected));
    check_bool "unsupported depth cannot reach a final request" true
      (Result.is_error (Complete_common.serialize_http_request
        ~stream:false ~config:selected ~messages ~tools:[])))
    [Reasoning_effort.None_;Minimal;Ultra];
  List.iter (fun reasoning_effort ->
    let disabled = {config with enable_thinking=Some false;reasoning_effort} in
    (match Provider_config.validate_reasoning_effort_request_typed disabled with
     | Error (Provider_config.Explicit_disable_outside_ladder _) -> ()
     | Ok () | Error _ -> Alcotest.fail "always-thinking model lacks typed disable rejection");
    check_bool "explicit disable fails public admission" true
      (Result.is_error (Complete_common.validate_all disabled));
    check_bool "explicit disable cannot reach a final request" true
      (Result.is_error (Complete_common.serialize_http_request
        ~stream:false ~config:disabled ~messages ~tools:[]))) [None;Some Reasoning_effort.High]
;;

let test_minimax_native_catalog_replay_for_model model_id =
  let config =
    Provider_config.make
      ~kind:Provider_config.OpenAI_compat
      ~provider_id:"minimax"
      ~model_id
      ~base_url:"https://api.minimax.io"
      ~request_path:"/v1/chat/completions"
      ()
  in
  let caps = match Provider_config.capabilities_for_config_model config with
    | Some caps -> caps
    | None -> Alcotest.failf "native MiniMax catalog did not resolve %S" model_id in
  check_bool "native catalog declares exact scalar Chat replay" true
    (caps.content_inline_reasoning=Capabilities.Think_tags_with_chat_replay);
  let dialect_contract = Reasoning_dialect.replay_contract (Reasoning_dialect.for_provider_config config) in
  check_bool "resolved dialect carries complete carrier identity" true
    (dialect_contract.content_carrier=Reasoning_replay_contract.Inline_chat_content);
  (match Reasoning_dialect.replay_capability_for_provider_config config with
   | Error detail -> Alcotest.fail detail
   | Ok capability -> check_bool "stable producer and request consumer bind carrier identity" true
       (capability.target.replay_contract.content_carrier=Inline_chat_content
        && capability.contract.content_carrier=Inline_chat_content));
  let call =
    `Assoc
      [ "id", `String "weather-call"
      ; "type", `String "function"
      ; "function", `Assoc
          [ "name", `String "weather"
          ; "arguments", `String {|{"city":"Seoul"}|}
          ]
      ]
  in
  let assistant response =
    let response = Complete_common.patch_telemetry response ~config None in
    match assistant_message_of_response response with
    | Ok message -> message
    | Error error -> Alcotest.fail (show_assistant_message_error error)
  in
  let sync ?(tool = true) content fields =
    match Parse.parse_openai_response_result_json
            ~content_inline_reasoning:caps.content_inline_reasoning
            (response_json ~content ~finish_reason:(if tool then "tool_calls" else "stop")
               ~message_fields:((if tool then ["tool_calls", `List [call]] else []) @ fields) ()) with
    | Ok response -> assistant response
    | Error error -> Alcotest.fail (Parse.parse_error_to_string error)
  in
  let stream ?(tool = true) content fields =
    let dialect = Reasoning_dialect.for_provider_config config in
    let inline_reasoning = match caps.content_inline_reasoning with
      | Capabilities.Think_tags | Capabilities.Think_tags_with_chat_replay -> true
      | Capabilities.No_content_inline_reasoning | Capabilities.Content_chunks -> false
    in
    let state = Streaming.create_openai_stream_state ~inline_reasoning
        ~preserve_inline_content:(caps.content_inline_reasoning=Capabilities.Think_tags_with_chat_replay) () in
    let acc = Complete_stream_acc.create_stream_acc () in
    let feed wire =
      let parsed = Openai_wire.parse_openai_sse_chunk
          ~streaming_reasoning:dialect.streaming wire in
      let events, _ = Streaming.openai_sse_parse_result_to_events state parsed in
      List.iter (Complete_stream_acc.accumulate_event acc) events
    in
    let chunk delta finish = Yojson.Safe.to_string
        (`Assoc ["id", `String "mini-response"; "model", `String model_id;
                 "choices", `List [`Assoc ["index", `Int 0; "delta", `Assoc delta;
                                           "finish_reason", finish]]]) in
    let indexed_call = match call with
      | `Assoc fields -> `Assoc (("index", `Int 0) :: fields)
      | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
        Alcotest.fail "tool fixture must be an object"
    in
    (match content with
     | `String text when text <> "" && String.for_all (fun byte -> Char.code byte < 128) text ->
       feed (chunk fields `Null);
       String.iter (fun byte -> feed (chunk ["content",`String (String.make 1 byte)] `Null)) text
     | _ -> feed (chunk (("content", content) :: fields) `Null));
    if tool then feed (chunk ["tool_calls", `List [indexed_call]] `Null);
    feed (chunk [] (`String (if tool then "tool_calls" else "stop")));
    feed "[DONE]";
    match Complete_stream_acc.finalize_stream_acc acc with
    | Ok response -> assistant response
    | Error _ -> Alcotest.fail "native MiniMax SSE fixture failed"
  in
  (* Original inline bytes must stay in content, independently of native
     sidechannel reasoning. ASCII stream inputs split every tag byte; Unicode deltas remain valid UTF-8. *)
  let cases =
    [ "split reasoning", `String "", ["reasoning_content", `String "check forecast"],
        Some "check forecast"
    ; "structured reasoning", `String "",
        [ "reasoning_content", `String "check forecast"
        ; "reasoning_details", `List [`Assoc
            ["type", `String "reasoning.text"; "id", `String "thought-1";
             "format", `String "MiniMax-response-v1"; "index", `Int 0;
             "text", `String "check forecast"]] ],
        Some "check forecast"
    ; "tool without thinking", `Null, [], None
    ; "explicit empty content", `String "", [], None
    ; "inline reasoning only", `String "<think>check forecast</think>", [], None
    ; "inline text and repeated reasoning", `String "before<think>x</think>middle<think>y</think>after", [], None
    ; "inline whitespace and Unicode", `String "  <think>검토\n</think> 답변  ", [], None
    ; "unfinished inline reasoning", `String "<think>unfinished", [], None
    ; "empty inline tags", `String "<think></think>", [], None
    ; "inline and independent native reasoning", `String "<think>inline thought</think>visible",
        ["reasoning_content",`String "native thought"], Some "native thought"
    ]
  in
  let last = match Parse.parse_openai_response_result_json
                     (response_json ~content:(`String "Sunny") ()) with
    | Ok response -> assistant response
    | Error error -> Alcotest.fail (Parse.parse_error_to_string error)
  in
  List.iter (fun (mode, parse) -> List.iter
    (fun (label, content, fields, expected_reasoning) ->
       let label = model_id ^ ": " ^ mode ^ ": " ^ label in
       let first = parse content fields in
       let history =
         [ msg User [Text "Weather?"]
         ; first
         ; msg Tool
             [ToolResult { tool_use_id = "weather-call"; content = "sunny"
                         ; outcome = Tool_succeeded; json = None; content_blocks = None }]
         ; last
         ; msg User [Text "And tomorrow?"]
         ]
       in
       let body = Backend_openai_request.build_request ~config ~messages:history ()
           |> Yojson.Safe.from_string in
       let wire = member "messages" body |> to_list in
       check_int (label ^ " keeps complete conversation") 5 (List.length wire);
       let replay = List.nth wire 1 in
       check_bool (label ^ " tool identity and arguments") true
         (member "tool_calls" replay = `List [call]);
       Alcotest.(check (option string)) (label ^ " keeps reasoning across human turn")
         expected_reasoning
         (match member "reasoning_content" replay with
          | `String text -> Some text
          | `Null -> None
          | `Assoc _ | `List _ | `Int _ | `Intlit _ | `Float _ | `Bool _ ->
            Alcotest.fail "reasoning_content is not a string");
       check_bool (label ^ " structured reasoning remains unchanged") true
         (member "reasoning_details" replay =
          match List.assoc_opt "reasoning_details" fields with
          | Some details -> details
          | None -> `Null);
       check_bool (label ^ " original content carrier preserved") true
         (member "content" replay = content);
       let visible = String.concat "\n" (List.filter_map (function Text text -> Some text
          | Thinking _ | ReasoningDetails _ | RedactedThinking _ | ToolUse _ | ToolResult _
          | ToolReference _ | Image _ | Document _ | Audio _ -> None) first.content) in
       let expected_visible = match content with
         | `String raw ->
           let split = Inline_reasoning_split.create () in
           let head = Inline_reasoning_split.feed_segments split raw in
           let pieces = head @ Inline_reasoning_split.flush_segments split in
           String.concat "\n" (List.filter_map (function Inline_reasoning_split.Text text -> Some text
             | Inline_reasoning_split.Reasoning _ -> None) pieces)
         | _ -> "" in
       check_string (label ^ " visible text excludes reasoning") expected_visible visible;
       let changed_config = {config with Provider_config.model_id="different-model"} in
       let changed = Backend_openai_request.build_request ~config:changed_config ~messages:history ()
          |> Yojson.Safe.from_string |> member "messages" |> to_list |> fun wire -> List.nth wire 1 in
       check_bool (label ^ " source change cannot replay raw carrier") true
         (member "content" changed = (if String.trim expected_visible="" then `Null else `String expected_visible));
       check_string (label ^ " answer without thinking retained") "Sunny"
         (member "content" (List.nth wire 3) |> to_string))
    cases) ["sync", (fun content fields -> sync content fields);
            "stream", (fun content fields -> stream content fields)];
  (* No tool or independent reasoning may make the payload predicate true.
     Exercise the real parser/accumulator, response cache, persisted message
     codec, source policy, projection, serializer and final request builder. *)
  List.iter (fun (mode, parse) ->
    List.iter (fun raw ->
      let first = parse (`String raw) [] in
      let media_store = Agent_core.History.Memory_store.create () in
      let media_failed error = Alcotest.fail (Agent_core.History.show_media_error error) in
      let first = match Agent_core.History.of_wire_message media_store first with
        | Ok message -> message | Error error -> media_failed error in
      let saved = Agent_core.Checkpoint.message_to_json first
          |> Yojson.Safe.to_string |> Yojson.Safe.from_string in
      let restored = match Agent_core.Checkpoint.message_of_json saved with
        | Error _ -> Alcotest.fail "tool-free MiniMax checkpoint round-trip failed"
        | Ok message ->
          (match Agent_core.History.to_wire_message media_store message with
           | Ok message -> message | Error error -> media_failed error) in
      let history = [msg User [Text "First"]; restored; msg User [Text "Next"]] in
      let wire config = Backend_openai_request.build_request ~config ~messages:history ()
          |> Yojson.Safe.from_string |> member "messages" |> to_list in
      let rendered = wire config in
      check_int (mode ^ " tool-free blank carrier keeps its history row") 3
        (List.length rendered);
      let replay = List.nth rendered 1 in
      check_string (mode ^ " retained row remains assistant") "assistant"
        (member "role" replay |> to_string);
      check_string (mode ^ " tool-free scalar bytes survive final request") raw
        (member "content" replay |> to_string);
      check_bool (mode ^ " no fabricated tool props up the empty carrier") true
        (member "tool_calls" replay = `Null && member "reasoning_content" replay = `Null);
      check_int (mode ^ " source mismatch still removes a blank assistant") 2
        (List.length (wire {config with Provider_config.model_id="different-model"})))
      [" \t "; " \n<think></think> "; " <think> \n </think> "];
    let details = `List [`Assoc
        ["type",`String "reasoning.encrypted"; "id",`String "opaque-only";
         "data",`String "opaque-provider-artifact"]] in
    let first = parse `Null ["reasoning_details",details] in
    let history = [msg User [Text "First"]; first; msg User [Text "Next"]] in
    let wire = Backend_openai_request.build_request ~config ~messages:history ()
        |> Yojson.Safe.from_string |> member "messages" |> to_list in
    check_int (model_id ^ mode ^ " opaque details keep the assistant row") 3
      (List.length wire);
    check_bool (model_id ^ mode ^ " opaque details survive without output control") true
      (member "reasoning_details" (List.nth wire 1)=details))
    ["sync", (fun content fields -> sync ~tool:false content fields);
     "stream", (fun content fields -> stream ~tool:false content fields)]
;;

let test_minimax_native_catalog_replay () =
  List.iter test_minimax_native_catalog_replay_for_model
    [ "MiniMax-M2"; "MiniMax-M2.1"; "MiniMax-M2.1-highspeed"
    ; "MiniMax-M2.5"; "MiniMax-M2.5-highspeed"
    ; "MiniMax-M2.7"; "MiniMax-M2.7-highspeed"
    ; "MiniMax-M3"; "MiniMax-M3.1-Flash"
    ];
  List.iter (fun model_id ->
    let config = Provider_config.make ~kind:Provider_config.Ollama
        ~provider_id:"ollama_cloud" ~model_id ~base_url:"https://ollama.com"
        ~request_path:"/api/chat" () in
    match Provider_config.capabilities_for_config_model config with
    | None -> Alcotest.failf "hosted MiniMax catalog did not resolve %S" model_id
    | Some caps ->
      check_bool "native carrier does not replace hosted MiniMax policy" true
        (caps.content_inline_reasoning=Capabilities.No_content_inline_reasoning))
    ["minimax-m2.7"; "minimax-m3"]
;;

let test_inline_carrier_validation_and_synthetic_stream () =
  let raw_content = "before<think>private</think>after" in
  let content = [Text "before";Thinking {content="private";signature=None};Text "after"] in
  let witness = match Inline_content_replay.make ~content ~raw_content ~block_indices:[0;1;2] with
    | Ok witness -> witness | Error detail -> Alcotest.fail detail in
  List.iter (fun (label,blocks,indices) ->
    check_bool label true (Result.is_error (Inline_content_replay.make ~content:blocks ~raw_content ~block_indices:indices)))
    ["uncovered appended Text is refused",content@[Text "new"],[0;1;2]
    ;"modified bound Text is refused",[Text "changed";Thinking {content="private";signature=None};Text "after"],[0;1;2]
    ;"duplicate occurrence is refused",content,[0;1;1;2]];
  check_bool "duplicate witness metadata is refused" true
    (Result.is_error (Inline_content_replay.of_metadata ~content
      [Inline_content_replay.metadata witness;Inline_content_replay.metadata witness]));
  let response = {id="inline-synthetic";model="minimax-m3";unreadable_tool_uses = []; stop_reason=EndTurn;content;usage=None;
    telemetry=Some {default_inference_telemetry with inline_content_replay=Some witness}} in
  let acc = Complete_stream_acc.create_stream_acc () in
  Streaming.emit_synthetic_events response (Complete_stream_acc.accumulate_event acc);
  (match Complete_stream_acc.finalize_stream_acc acc with
   | Ok reread -> check_bool "synthetic stream preserves exact witness" true
       (Option.bind reread.telemetry (fun telemetry -> telemetry.inline_content_replay)=Some witness)
   | Error _ -> Alcotest.fail "synthetic inline stream failed");
  let interleaved = [Text "before";ToolUse {id="unknown";name="missing";input=`Assoc []};
    Thinking {content="private";signature=None};Text "after"] in
  let interleaved_witness = match Inline_content_replay.make ~content:interleaved ~raw_content ~block_indices:[0;2;3] with
    | Ok replay -> replay | Error detail -> Alcotest.fail detail in
  let config = Provider_config.make ~kind:OpenAI_compat ~provider_id:"minimax"
      ~model_id:"minimax-m3" ~base_url:"https://api.minimax.io"
      ~model_capabilities_override:(require_model_capabilities "minimax-m3") () in
  let replay_capability = match Reasoning_dialect.replay_capability_for_provider_config
      ~tools_present:true config with Ok cap -> cap | Error error -> Alcotest.fail error in
  let msg = make_message ~role:Assistant ~metadata:(Inline_content_replay.metadata interleaved_witness
      :: Reasoning_source.metadata replay_capability.target) interleaved in
  (match Serialize.dialect_messages_of_history ~content_inline_reasoning:Capabilities.Think_tags_with_chat_replay
      ~replay_capability ~stream:true (Reasoning_dialect.for_provider_config config)
      [make_message ~role:User [Text "use the tool"];msg] with
   | Ok [_; wire] ->
     check_string "inline content stays byte exact" raw_content (member "content" wire |> to_string);
     check_string "interleaved tool stays addressable" "unknown"
       (member "tool_calls" wire |> to_list |> List.hd |> member "id" |> to_string)
   | Ok _ -> Alcotest.fail "unexpected message grouping"
   | Error error -> Alcotest.fail (Reasoning_history_projection.error_to_string error));
  let interleaved_response = {response with content=interleaved;
    telemetry=Some {default_inference_telemetry with inline_content_replay=Some interleaved_witness}} in
  let unreadable =
    { tool_use_id = "damaged"; tool_name = "lookup"; tool_use_ordinal = 0
    ; arguments = "[]"; arguments_problem = Tool_call_input.Not_object; arguments_assembly = None }
  in
  let shifted = { interleaved_response with unreadable_tool_uses = [unreadable] } in
  let acc = Complete_stream_acc.create_stream_acc () in
  let replay_indices = ref None in
  Streaming.emit_synthetic_events shifted (fun event ->
    (match event with InlineContentReplay { block_indices; _ } -> replay_indices := Some block_indices
     | _ -> ());
    Complete_stream_acc.accumulate_event acc event);
  Alcotest.(check (option (list int))) "unreadable call shifts the wire positions"
    (Some [0; 3; 4]) !replay_indices;
  (match Complete_stream_acc.finalize_stream_acc acc with
   | Ok reread -> check_bool "consumer restores the original inline positions" true
       (Option.bind reread.telemetry (fun t -> t.inline_content_replay) = Some interleaved_witness)
   | Error _ -> Alcotest.fail "failed to reassemble inline content around an unreadable call");
  let admission = Agent_core.Agent_tools.admit_tool_use_names
      ~stop_reason:interleaved_response.stop_reason ~unreadable_tool_uses:[]
      (Agent_core.Agent_tools.build_index []) interleaved in
  (match retain_response_content ~retained_indices:admission.retained_content_indices
      ~content:admission.admitted interleaved_response with
   | Error detail -> Alcotest.fail detail
   | Ok retained ->
     check_bool "tool admission remaps the exact carrier occurrences" true
       (Option.bind retained.telemetry (fun telemetry -> telemetry.inline_content_replay)=Some witness);
     check_bool "admitted carrier can enter canonical history" true
       (Result.is_ok (assistant_message_of_response (Complete_common.patch_telemetry retained ~config None))));
  let partial = [Text "before";Text "after"] in
  (match Inline_content_replay.retain_metadata ~original_content:content ~content:partial
      ~retained_indices:[0;2] [Inline_content_replay.metadata witness] with
   | Ok metadata -> check_bool "excluded thinking removes raw carrier" true (metadata=[])
   | Error detail -> Alcotest.fail detail)
;;

let test_parse_reasoning_details_rejects_malformed () =
  let expect_error label expected_prefix reasoning_details =
    let json =
      response_json
        ~content:(`String "")
        ~finish_reason:"tool_calls"
        ~message_fields:
          [ "reasoning_content", `String "use weather tool"
          ; "reasoning_details", reasoning_details
          ; ( "tool_calls"
            , `List
                [ `Assoc
                    [ "id", `String "call-1"
                    ; "type", `String "function"
                    ; ( "function"
                      , `Assoc
                          [ "name", `String "get_weather"
                          ; "arguments", `String {|{"location":"San Francisco, US"}|}
                          ] )
                    ]
                ] )
          ]
        ()
    in
    match Parse.parse_openai_response_result (Yojson.Safe.to_string json) with
    | Error msg ->
      check_bool
        label
        true
        (String.starts_with ~prefix:expected_prefix (Parse.parse_error_to_string msg))
    | Ok _ -> Alcotest.fail (label ^ " should fail closed")
  in
  expect_error
    "non-list reasoning_details"
    "malformed_reasoning_details:not_list"
    (`Assoc [ "text", `String "bad shape" ]);
  expect_error
    "non-object reasoning detail"
    "malformed_reasoning_details:index:1:not_object"
    (`List
        [ `Assoc
            [ "type", `String "reasoning.text"
            ; "id", `String "reasoning-text-1"
            ; "text", `String "valid"
            ]
        ; `String "bad detail"
        ])
;;

let test_reasoning_only_stays_thinking_and_never_reinjected_on_replay () =
  (* End-to-end #2236 regression guard. Provider-agnostic: it exercises the
     Types<->serialize boundary every OpenAI-compatible family (DeepSeek, Kimi,
     Qwen, GLM, Ollama) shares, so one assertion here covers all of them.

     A reasoning-only reply must stay typed as [Thinking] in canonical content;
     it is never promoted to a [Text] answer block. On the next turn the request
     serializer must not surface that reasoning as the assistant "content"
     (answer) field -- otherwise the model is re-fed its own reasoning as a
     finalized answer and re-reasons over it: the parrot / infinite-recursion
     loop. Promotion (the removed mechanism) erased the type distinction and is
     exactly what made the leak possible. *)
  let reasoning_text = "최종 답은 42" in
  let json =
    response_json
      ~content:(`String "")
      ~finish_reason:"stop"
      ~message_fields:[ "reasoning_content", `String reasoning_text ]
      ()
  in
  let response =
    match Parse.parse_openai_response_result (Yojson.Safe.to_string json) with
    | Ok r -> r
    | Error msg ->
      Alcotest.fail ("unexpected parse error: " ^ Parse.parse_error_to_string msg)
  in
  let has_text =
    List.exists
      (function
        | Llm_provider.Types.Text _ -> true
        | _ -> false)
      response.content
  in
  let has_thinking =
    List.exists
      (function
        | Llm_provider.Types.Thinking { content; _ } -> String.trim content = reasoning_text
        | _ -> false)
      response.content
  in
  check_bool "reasoning stays typed as Thinking in canonical content" true has_thinking;
  check_bool "reasoning is never promoted to a Text answer block" false has_text;
  let assistant_msg = msg Assistant response.content in
  let serialized = Serialize.openai_messages_of_message assistant_msg in
  let assistant_json = only "assistant message" serialized in
  let content_str =
    match member "content" assistant_json with
    | `String s -> s
    | _ -> ""
  in
  check_bool
    "reasoning must NOT be re-injected as assistant answer content on replay"
    false
    (String.trim content_str = reasoning_text);
  (* Stronger than "not equal to the reasoning text": a reasoning-only reply has
     no Text answer block, so the serialized assistant [content] must be empty.
     This catches any future leak that smuggles the reasoning into [content] in a
     transformed shape (truncated, prefixed, re-encoded) rather than verbatim. *)
  check_string
    "reasoning-only reply serializes to empty assistant content"
    ""
    (String.trim content_str)
;;

let test_parse_think_tags_split_into_thinking_and_text () =
  (* Capability-gated inline-reasoning split (the glm/ollama-cloud sync leak):
     when the resolved catalog contract is [Think_tags], a sync completion whose
     [content] carries <think>...</think> parses to a [Thinking] block plus a
     [Text] block holding exactly the post-tag answer. *)
  let json =
    response_json ~content:(`String "<think>internal monologue</think>Final answer") ()
  in
  let response =
    match
      Parse.parse_openai_response_result
        ~content_inline_reasoning:Capabilities.Think_tags
        (Yojson.Safe.to_string json)
    with
    | Ok r -> r
    | Error msg ->
      Alcotest.fail ("unexpected parse error: " ^ Parse.parse_error_to_string msg)
  in
  (match response.content with
   | [ Thinking { content = thinking; signature = None }; Text text ] ->
     check_string "tagged reasoning becomes a Thinking block" "internal monologue" thinking;
     check_string "visible answer is exactly the post-tag text" "Final answer" text
   | content ->
     Alcotest.failf "expected [Thinking; Text], got %d blocks" (List.length content));
  let visible_text =
    response.content
    |> List.filter_map (function
         | Llm_provider.Types.Text text -> Some text
         | _ -> None)
    |> String.concat ""
  in
  check_bool
    "assistant-visible text carries no reasoning"
    false
    (contains ~needle:"internal monologue" visible_text)
;;

let test_parse_unterminated_think_tag_stays_reasoning_only () =
  (* A cut reply (unterminated <think>) is all reasoning and no visible text —
     the same contract as the reasoning-only test above: reasoning must never
     become visible [Text], and the reply is not an empty completion because
     the [Thinking] block keeps content non-empty. *)
  let json = response_json ~content:(`String "<think>internal monologue") () in
  let response =
    match
      Parse.parse_openai_response_result
        ~content_inline_reasoning:Capabilities.Think_tags
        (Yojson.Safe.to_string json)
    with
    | Ok r -> r
    | Error msg ->
      Alcotest.fail ("unexpected parse error: " ^ Parse.parse_error_to_string msg)
  in
  match response.content with
  | [ Thinking { content = thinking; signature = None } ] ->
    check_string "unterminated tag content stays reasoning" "internal monologue" thinking
  | content ->
    Alcotest.failf "expected [Thinking] only, got %d blocks" (List.length content)
;;

let test_parse_think_tags_passthrough_without_capability () =
  (* Default [No_content_inline_reasoning]: [content] passes through
     byte-identical, tags included — no heuristic splitting on suspicion. *)
  let raw = "<think>internal monologue</think>Final answer" in
  let json = response_json ~content:(`String raw) () in
  let response = parse_ok json in
  match response.content with
  | [ Text text ] -> check_string "content byte-identical without capability" raw text
  | content ->
    Alcotest.failf "expected [Text] only, got %d blocks" (List.length content)
;;

let test_parse_reasoning_without_reported_tokens_preserves_fenced_json () =
  let json =
    response_json
      ~content:(`String "```json\n{\"ok\":true}\n```")
      ~message_fields:[ "reasoning", `String "abcdefghij" ]
      ()
  in
  let response = parse_ok json in
  (match response.content with
   | [ Thinking { content = "abcdefghij"; _ }; Text "```json\n{\"ok\":true}\n```" ] -> ()
   | _ -> Alcotest.fail "expected reasoning and lossless fenced JSON text");
  match response.telemetry with
  | Some { timings = None; reasoning_tokens = None; _ } -> ()
  | _ -> Alcotest.fail "reasoning tokens must remain absent when provider omits them"
;;

let test_parse_tool_calls_rejects_malformed_and_does_not_drop () =
  let json =
    response_json
      ~content:`Null
      ~finish_reason:"unexpected-finish"
      ~message_fields:
        [ ( "tool_calls"
          , `List
              [ `Assoc
                  [ "id", `String "call-ok"
                  ; ( "function"
                    , `Assoc
                        [ "name", `String "lookup"
                        ; "arguments", `String {|{"city":"Seoul"}|}
                        ] )
                  ]
              ; `Assoc [ "id", `String "broken"; "function", `Assoc [] ]
              ] )
        ]
      ()
  in
  match Parse.parse_openai_response_result (Yojson.Safe.to_string json) with
  | Error msg ->
    check_bool
      "malformed tool call is not silently dropped"
      true
      (String.starts_with
         ~prefix:"malformed_tool_call:index:1:"
         (Parse.parse_error_to_string msg))
  | Ok _ -> Alcotest.fail "expected malformed tool_calls to fail closed"
;;

let test_parse_tool_calls_keeps_malformed_arguments_unreadable () =
  let json =
    response_json
      ~content:`Null
      ~finish_reason:"tool_calls"
      ~message_fields:
        [ ( "tool_calls"
          , `List
              [ `Assoc
                  [ "id", `String "call-bad"
                  ; ( "function"
                    , `Assoc
                        [ "name", `String "lookup"; "arguments", `String {|{"city":|} ] )
                  ]
              ] )
        ]
      ()
  in
  match Parse.parse_openai_response_result (Yojson.Safe.to_string json) with
  | Ok response ->
    (* Not repaired and not run: the call leaves [content] whole. *)
    check_bool "no runnable call" true (response.content = []);
    (match response.unreadable_tool_uses with
     | [ { tool_use_id; tool_name; tool_use_ordinal; arguments; arguments_problem; arguments_assembly } ]
       ->
       check_string "id" "call-bad" tool_use_id;
       Alcotest.(check int) "first tool call" 0 tool_use_ordinal;
       check_string "name" "lookup" tool_name;
       check_string "argument text" {|{"city":|} arguments;
       check_bool
         "invalid json"
         true
         (match arguments_problem with
          | Tool_call_input.Invalid_json _ -> true
          | Tool_call_input.Not_object -> false);
       check_bool "arrived whole" true (Option.is_none arguments_assembly)
     | _ -> Alcotest.fail "expected one unreadable tool use");
    check_string "tool stop" "tool_use" (stop_reason_to_string response.stop_reason)
  | Error msg ->
    Alcotest.failf "the response stands without the call: %s" (Parse.parse_error_to_string msg)
;;

(* [ok, broken, ok] through the non-streamed fallback: the synthetic stream
   emits the broken call at its place among the tool calls, so a consumer
   counting streamed tool blocks sees three, and the accumulator reads the
   same response back. *)
let test_unreadable_call_keeps_its_place_through_the_synthetic_stream () =
  let call id arguments =
    `Assoc
      [ "id", `String id
      ; "function", `Assoc [ "name", `String "lookup"; "arguments", `String arguments ]
      ]
  in
  let response =
    parse_ok
      (response_json
         ~content:`Null
         ~finish_reason:"tool_calls"
         ~message_fields:
           [ ( "tool_calls"
             , `List [ call "c0" "{}"; call "c1" {|{"city":"Paris""x"}|}; call "c2" "{}" ] )
           ]
         ())
  in
  let tool_blocks = ref 0 in
  let acc = Complete_stream_acc.create_stream_acc () in
  Streaming.emit_synthetic_events response (fun event ->
    (match event with
     | ContentBlockStart { content_type = "tool_use"; _ } -> incr tool_blocks
     | _ -> ());
    Complete_stream_acc.accumulate_event acc event);
  Alcotest.(check int) "every wire tool call is a streamed block" 3 !tool_blocks;
  match Complete_stream_acc.finalize_stream_acc acc with
  | Error _ -> Alcotest.fail "synthetic stream failed"
  | Ok reread ->
    let ids =
      List.filter_map
        (function
          | ToolUse { id; _ } -> Some id
          | Text _ | Thinking _ | ReasoningDetails _ | RedactedThinking _ | ToolResult _
          | ToolReference _ | Image _ | Document _ | Audio _ -> None)
        reread.content
    in
    Alcotest.(check (list string)) "readable calls" [ "c0"; "c2" ] ids;
    (match reread.unreadable_tool_uses with
     | [ { tool_use_id = "c1"; tool_use_ordinal = 1; _ } ] -> ()
     | _ -> Alcotest.fail "expected c1 at tool ordinal 1")
;;

(* The response type does not order [unreadable_tool_uses]; the synthetic
   stream still has to put each call at its ordinal, or the keeper seal binds
   a readable call to another call's block. *)
let test_synthetic_stream_places_unreadable_calls_by_ordinal_not_list_order () =
  let unreadable id ordinal : unreadable_tool_use =
    { tool_use_id = id
    ; tool_name = "lookup"
    ; tool_use_ordinal = ordinal
    ; arguments = "[]"
    ; arguments_problem = Tool_call_input.Not_object
    ; arguments_assembly = None
    }
  in
  let readable id = ToolUse { id; name = "lookup"; input = `Assoc [] } in
  let response : api_response =
    { id = "resp-unsorted"
    ; model = "mock"
    ; stop_reason = StopToolUse
    ; content = [ readable "c0"; readable "c3" ]
    ; unreadable_tool_uses = [ unreadable "c2" 2; unreadable "c1" 1 ]
    ; usage = None
    ; telemetry = None
    }
  in
  let streamed = ref [] in
  Streaming.emit_synthetic_events response (function
    | ContentBlockStart { content_type = "tool_use"; tool_id = Some id; _ } ->
      streamed := id :: !streamed
    | _ -> ());
  Alcotest.(check (list string))
    "tool blocks in ordinal order"
    [ "c0"; "c1"; "c2"; "c3" ]
    (List.rev !streamed)
;;

(* A call the length limit cut off is unfinished, not unreadable. *)
let test_length_cut_call_is_not_unreadable () =
  let response =
    parse_ok
      (response_json
         ~content:`Null
         ~finish_reason:"length"
         ~message_fields:
           [ ( "tool_calls"
             , `List
                 [ `Assoc
                     [ "id", `String "call-cut"
                     ; ( "function"
                       , `Assoc [ "name", `String "lookup"; "arguments", `String {|{"city":|} ]
                       )
                     ]
                 ] )
           ]
         ())
  in
  Alcotest.(check int) "no unreadable call" 0 (List.length response.unreadable_tool_uses);
  check_string "length stop" "max_tokens" (stop_reason_to_string response.stop_reason)
;;

let test_parse_tool_calls_keeps_non_object_arguments_unreadable () =
  List.iter
    (fun (label, arguments) ->
       let json =
         response_json
           ~content:`Null
           ~finish_reason:"tool_calls"
           ~message_fields:
             [ ( "tool_calls"
               , `List
                   [ `Assoc
                       [ "id", `String "call-non-object"
                       ; ( "function"
                         , `Assoc
                             [ "name", `String "lookup"; "arguments", `String arguments ]
                         )
                       ]
                   ] )
             ]
           ()
       in
       match Parse.parse_openai_response_result (Yojson.Safe.to_string json) with
       | Ok response ->
         (match response.unreadable_tool_uses with
          | [ { arguments_problem = Tool_call_input.Not_object; arguments = observed; _ } ] ->
            check_string (label ^ " argument text") arguments observed
          | _ -> Alcotest.fail (label ^ " expected one not_object call"))
       | Error msg ->
         Alcotest.failf "%s: the response stands without the call: %s" label
           (Parse.parse_error_to_string msg))
    [ "number", "42"
    ; "array", "[]"
    ; "boolean", "true"
    ; "null", "null"
    ; "string", {|"value"|}
    ]
;;

let suites =
  [ ( "tool calls and reasoning"
    , [ Alcotest.test_case
            "reasoning without token estimate preserves fenced JSON"
            `Quick
            test_parse_reasoning_without_reported_tokens_preserves_fenced_json
      ; Alcotest.test_case
            "tool calls reject malformed"
            `Quick
            test_parse_tool_calls_rejects_malformed_and_does_not_drop
      ; Alcotest.test_case
            "tool calls keep malformed arguments unreadable"
            `Quick
            test_parse_tool_calls_keeps_malformed_arguments_unreadable
      ; Alcotest.test_case
            "tool calls keep non-object arguments unreadable"
            `Quick
            test_parse_tool_calls_keeps_non_object_arguments_unreadable
      ; Alcotest.test_case
            "unreadable call keeps its place through the synthetic stream"
            `Quick
            test_unreadable_call_keeps_its_place_through_the_synthetic_stream
      ; Alcotest.test_case
            "synthetic stream places unreadable calls by ordinal"
            `Quick
            test_synthetic_stream_places_unreadable_calls_by_ordinal_not_list_order
      ; Alcotest.test_case
            "a length-cut call is not unreadable"
            `Quick
            test_length_cut_call_is_not_unreadable
      ; Alcotest.test_case
            "reasoning_content and tool_calls coexist"
            `Quick
            test_parse_reasoning_content_and_tool_calls_coexist
      ; Alcotest.test_case
            "reasoning_details and tool_calls coexist"
            `Quick
            test_parse_reasoning_details_and_tool_calls_coexist
      ; Alcotest.test_case "non-executable wire admission omits result-less calls" `Quick
            test_non_executable_wire_admission_omits_resultless_tool_calls
      ; Alcotest.test_case "DeepSeek direct Chat low effort by model" `Quick
            test_deepseek_direct_low_by_model
      ; Alcotest.test_case "MiniMax M3.1 native Chat depth control" `Quick
            test_minimax_m31_native_effort
      ; Alcotest.test_case
            "MiniMax native catalog parse/history/request replay"
            `Quick
            test_minimax_native_catalog_replay
      ; Alcotest.test_case "inline carrier trust boundary and synthetic stream" `Quick
            test_inline_carrier_validation_and_synthetic_stream
      ; Alcotest.test_case
            "reasoning_details rejects malformed"
            `Quick
            test_parse_reasoning_details_rejects_malformed
      ; Alcotest.test_case
            "reasoning-only stays Thinking and is never re-injected on replay"
            `Quick
            test_reasoning_only_stays_thinking_and_never_reinjected_on_replay
      ; Alcotest.test_case
            "think_tags capability splits inline reasoning out of content"
            `Quick
            test_parse_think_tags_split_into_thinking_and_text
      ; Alcotest.test_case
            "unterminated think tag stays reasoning-only"
            `Quick
            test_parse_unterminated_think_tag_stays_reasoning_only
      ; Alcotest.test_case
            "content is byte-identical without think_tags capability"
            `Quick
            test_parse_think_tags_passthrough_without_capability
      ] )
  ]
