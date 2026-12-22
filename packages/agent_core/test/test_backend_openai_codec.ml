open Llm_provider
open Types
module Parse = Backend_openai_parse
module Responses = Backend_openai_responses
module Serialize = Backend_openai_serialize

let check_string = Alcotest.(check string)
let check_int = Alcotest.(check int)
let check_bool = Alcotest.(check bool)
let check_float = Alcotest.(check (float 0.0001))

(* Local substring search: this suite links no shared string util. *)
let contains ~needle haystack =
  let nl = String.length needle
  and hl = String.length haystack in
  let rec at i = i + nl <= hl && (String.sub haystack i nl = needle || at (i + 1)) in
  nl = 0 || at 0
;;

let msg role content : message =
  { origin = Llm_provider.Types.Conversation;  role; content; name = None; tool_call_id = None; metadata = [] }
;;

let content_has_reasoning =
  List.exists (function
    | Thinking _ | ReasoningDetails _ | RedactedThinking _ -> true
    | Text _ | ToolUse _ | ToolReference _ | ToolResult _ | Image _ | Document _ | Audio _ -> false)
;;

let reasoning_source_for_dialect dialect =
  let provider_instance =
    Reasoning_source.provider_instance
      ~base_url:"https://codec.test"
      ~request_path:"/v1/chat/completions"
  in
  match
    Reasoning_source.create
      ~provider_kind:Provider_kind.OpenAI_compat
      ~provider_instance
      ~canonical_model_id:"codec-test"
      ~replay_contract:(Reasoning_dialect.replay_contract dialect)
  with
  | Ok source -> source
  | Error detail -> Alcotest.failf "invalid codec-test reasoning source: %s" detail
;;

let replay_capability_for_dialect dialect : Reasoning_dialect.replay_capability =
  { target = reasoning_source_for_dialect dialect
  ; contract = Reasoning_dialect.replay_contract dialect
  ; rotation = Reasoning_dialect.rotation_policy dialect
  }
;;

let reasoning_source_for_config config =
  match Reasoning_dialect.reasoning_source_for_provider_config config with
  | Ok source -> source
  | Error detail -> Alcotest.failf "invalid reasoning source fixture: %s" detail
;;

let stamp_reasoning_history reasoning_source (messages : message list) =
  List.map
    (fun (message : message) ->
       match message.role, content_has_reasoning message.content with
       | Assistant, true ->
         { message with metadata = Reasoning_source.metadata reasoning_source }
       | (System | User | Tool), _ | Assistant, false -> message)
    messages
;;

let dialect_messages_of_history
      ?assistant_tool_content_format
      dialect
      (messages : message list)
  =
  let replay_capability = replay_capability_for_dialect dialect in
  let messages = stamp_reasoning_history replay_capability.target messages in
  match
    Serialize.dialect_messages_of_history
      ?assistant_tool_content_format
      ~replay_capability
      ~stream:false
      dialect
      messages
  with
  | Ok wire -> wire
  | Error error ->
    Alcotest.failf
      "typed reasoning replay projection failed: %s"
      (Reasoning_history_projection.error_to_string error)
;;

let render_single_dialect_message ?assistant_tool_content_format dialect message =
  dialect_messages_of_history ?assistant_tool_content_format dialect [ message ]
;;

let ollama_messages ~supports_image_input messages =
  let caps = Capabilities.default_capabilities in
  match
    Serialize.ollama_messages_of_history
      ~modality_priority:caps.modality_priority
      ~supports_image_input
      ~supports_document_input:caps.supports_document_input
      messages
  with
  | Ok messages -> messages
  | Error error -> Alcotest.fail ("Ollama history serialization failed: " ^ error)
;;

let only label = function
  | [ x ] -> x
  | xs ->
    Alcotest.fail (Printf.sprintf "expected one %s item, got %d" label (List.length xs))
;;

let as_list label = function
  | `List xs -> xs
  | json ->
    Alcotest.fail
      (Printf.sprintf "expected %s list, got %s" label (Yojson.Safe.to_string json))
;;

let expect_invalid_arg label f =
  match f () with
  | exception Invalid_argument _ -> ()
  | _ -> Alcotest.fail (label ^ " should fail closed with Invalid_argument")
;;

let member key json = Yojson.Safe.Util.member key json
let to_string json = Yojson.Safe.Util.to_string json
let to_int json = Yojson.Safe.Util.to_int json
let to_list json = Yojson.Safe.Util.to_list json

let require_model_capabilities model_id =
  match Capabilities.for_model_id model_id with
  | Some capabilities -> capabilities
  | None -> Alcotest.failf "missing declared capabilities for %S" model_id
;;

let response_json ?(content = `String "ok") ?(finish_reason = "stop") ?message_fields () =
  let message_fields =
    match message_fields with
    | Some fields -> ("content", content) :: fields
    | None -> [ "content", content ]
  in
  `Assoc
    [ "id", `String "chatcmpl-test"
    ; "model", `String "provider-d-test"
    ; ( "choices"
      , `List
          [ `Assoc
              [ "finish_reason", `String finish_reason; "message", `Assoc message_fields ]
          ] )
    ]
;;

let parse_ok json =
  match Parse.parse_openai_response_result (Yojson.Safe.to_string json) with
  | Ok response -> response
  | Error msg ->
    Alcotest.fail ("unexpected parse error: " ^ Parse.parse_error_to_string msg)
;;

(* Symmetric to [parse_ok]: assert the fail-closed all-empty 200 path
   (agent-core boundary). Returns the [Empty_completion] payload, which preserves
   [stop_reason]/[usage]/[telemetry] for downstream inspection. *)
let parse_empty json : Parse.empty_completion =
  match Parse.parse_openai_response_result (Yojson.Safe.to_string json) with
  | Error (Parse.Empty_completion e) -> e
  | Error msg ->
    Alcotest.fail
      ("expected Empty_completion, got error: " ^ Parse.parse_error_to_string msg)
  | Ok _ -> Alcotest.fail "expected Empty_completion, got Ok"
;;

let parse_provider_error label body =
  match Parse.parse_openai_response_result body with
  | Error (Parse.Provider_error { message; error_type; provider_status; report = _ }) ->
    message, error_type, provider_status
  | Error (Parse.Unreadable_response reason) ->
    Alcotest.failf "%s: read as unreadable (%s)" label reason
  | Error (Parse.Empty_completion _) ->
    Alcotest.failf "%s: read as an empty completion" label
  | Ok _ -> Alcotest.failf "%s: read as a completed response" label
;;

let declared_status (provider_status : provider_status option) =
  Option.map (fun (declared : provider_status) -> declared.status) provider_status
;;

(* A 200 whose choice finished with "error" is the provider failing, not a
   stop reason (OpenRouter's normalized finish_reason vocabulary). *)
let test_parse_error_finish_is_a_provider_error () =
  let message, _, provider_status =
    parse_provider_error
      "choice error"
      {|{"id":"c","model":"m","choices":[{"index":0,"finish_reason":"error","message":{"content":"partial"},"error":{"code":502,"message":"Provider disconnected"}}]}|}
  in
  check_string "message" "Provider disconnected" message;
  Alcotest.(check (option int)) "declared status" (Some 502) (declared_status provider_status);
  Alcotest.(check (option string))
    "the body is the choice's error object alone"
    (Some {|{"error":{"code":502,"message":"Provider disconnected"}}|})
    (Option.map (fun (declared : provider_status) -> declared.error_body) provider_status);
  let _, _, provider_status =
    parse_provider_error
      "no error object"
      {|{"id":"c","model":"m","choices":[{"index":0,"finish_reason":"error","message":{"content":"partial"}}]}|}
  in
  Alcotest.(check (option int)) "no status to read" None (declared_status provider_status)
;;

let test_parse_top_level_error_declares_status () =
  let message, error_type, provider_status =
    parse_provider_error
      "top-level error"
      {|{"error":{"code":429,"message":"rate limited","metadata":{"error_type":"rate_limit_exceeded"}}}|}
  in
  check_string "message" "rate limited" message;
  Alcotest.(check (option string))
    "OpenRouter's metadata error_type"
    (Some "rate_limit_exceeded")
    error_type;
  Alcotest.(check (option int)) "declared status" (Some 429) (declared_status provider_status);
  let message, _, provider_status =
    parse_provider_error "string code" {|{"error":{"code":"1261","message":"Prompt exceeds max length"}}|}
  in
  check_string "message" "Prompt exceeds max length" message;
  Alcotest.(check (option int))
    "a vendor code declares no status"
    None
    (declared_status provider_status);
  let _, _, provider_status =
    parse_provider_error "4xx code" {|{"error":{"code":403,"message":"moderation"}}|}
  in
  Alcotest.(check (option int))
    "a 4xx is not a provider condition"
    None
    (declared_status provider_status)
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
  let projected_calls = Canonical_tool.tool_calls_of_response response in
  (match projected_calls with
   | [ { Canonical_tool.adjacent_reasoning =
           Canonical_tool.Adjacent_reasoning
             [ { Canonical_tool.kind = Canonical_tool.Visible_thinking
               ; order_index = 0
               ; signature = None
               }
             ]
       ; _
       }
     ] -> ()
   | _ -> Alcotest.fail "expected one visible adjacent reasoning block");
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
    match Provider_registry.find (Provider_registry.default ()) "deepseek" with
    | Some entry -> entry
    | None -> Alcotest.fail "direct DeepSeek provider is absent"
  in
  let config model_id =
    Provider_config.make ~kind:entry.defaults.kind ~provider_id:entry.name ~model_id
      ~base_url:entry.defaults.base_url ~request_path:entry.defaults.request_path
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
  let entry = match Provider_registry.find (Provider_registry.default ()) "minimax" with
    | Some entry -> entry
    | None -> Alcotest.fail "native MiniMax provider is absent" in
  let config = Provider_config.make ~kind:entry.defaults.kind ~provider_id:entry.name
      ~model_id:"MiniMax-M3.1-Flash" ~base_url:entry.defaults.base_url
      ~request_path:entry.defaults.request_path ~max_tokens:128 () in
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
    let response = Cache.response_to_json response |> Yojson.Safe.to_string
      |> Yojson.Safe.from_string |> Cache.response_of_json in
    let response = match response with Some response -> response
      | None -> Alcotest.fail "MiniMax response cache round-trip failed" in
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

let test_content_parts_cover_modalities () =
  let parts =
    Serialize.openai_content_parts_of_blocks
      [ Text "hello"
      ; Image { media_type = "image/png"; source = Types.Base64 "img" }
      ; Document
          { media_type = "application/pdf"; source = Types.Base64 "doc" }
      ; Audio { media_type = "wav"; source = Types.Base64 "aud" }
      ; Thinking { signature = None; content = "hidden" }
      ; RedactedThinking "redacted"
      ; ToolUse { id = "tc"; name = "tool"; input = `Assoc [] }
      ]
  in
  check_int "parts" 4 (List.length parts);
  let text = List.nth parts 0 in
  check_string "text type" "text" (member "type" text |> to_string);
  check_string "text value" "hello" (member "text" text |> to_string);
  let image = List.nth parts 1 in
  check_string "image type" "image_url" (member "type" image |> to_string);
  check_string
    "image url"
    "data:image/png;base64,img"
    (member "image_url" image |> member "url" |> to_string);
  let document = List.nth parts 2 in
  (* agent-core boundary: a document is emitted as the Chat Completions [file] part. It
     used to be relabelled [image_url], which silently retyped the block as an
     image. *)
  check_string "document type" "file" (member "type" document |> to_string);
  check_string
    "document file_data"
    "data:application/pdf;base64,doc"
    (member "file" document |> member "file_data" |> to_string);
  let audio = List.nth parts 3 in
  check_string "audio type" "input_audio" (member "type" audio |> to_string);
  check_string
    "audio format"
    "wav"
    (member "input_audio" audio |> member "format" |> to_string)

let test_content_parts_reference_carriers () =
  (* The two reference carriers stop dying at base64_data_url's
     unsupported-source rejection and reach their native wire forms — an
     external URL stays the image_url, a Files API id becomes the [file]
     part's file_id. *)
  let parts =
    Serialize.openai_content_parts_of_blocks
      [ Image { media_type = "image/png"; source = Types.Url "https://example.com/a.png" }
      ; Image { media_type = "image/png"; source = Types.File_id "file-api-1" }
      ]
  in
  check_int "reference parts" 2 (List.length parts);
  let url_part = List.nth parts 0 in
  check_string "url carrier type" "image_url" (member "type" url_part |> to_string);
  check_string
    "url carrier passthrough"
    "https://example.com/a.png"
    (member "image_url" url_part |> member "url" |> to_string);
  let file_part = List.nth parts 1 in
  check_string "file carrier type" "file" (member "type" file_part |> to_string);
  check_string
    "file carrier id"
    "file-api-1"
    (member "file" file_part |> member "file_id" |> to_string)
;;

let test_non_base64_media_source_fails_closed () =
  (* OpenAI chat images and Responses documents support native reference
     carriers ([image_url]/[file_id] and [input_file] with [file_id]/[file_url]
     since #53575). The fail-closed contract remains for backends and media
     kinds with no native reference carrier: ollama rejects a URL image, and
     the Responses surface rejects non-base64 audio ([File_id]/[Url]). *)
  let caps = Capabilities.default_capabilities in
  Alcotest.(check bool)
    "ollama image url fails closed as typed Error"
    true
    (Result.is_error
       (Serialize.ollama_messages_of_history
          ~modality_priority:caps.modality_priority
          ~supports_image_input:true
          ~supports_document_input:caps.supports_document_input
          [ msg
              User
              [ Image
                  { media_type = "image/png"
                  ; source = Types.Url "https://example.invalid/image.png"
                  }
              ]
          ]));
  let media_capable_config =
    Provider_config.make
      ~kind:Provider_config.OpenAI_compat
      ~model_id:"gpt-test"
      ~base_url:""
      ~model_capabilities_override:
        { Capabilities.openai_compat_chat_capabilities with
          supports_document_input = true
        ; supports_audio_input = true
        }
      ()
  in
  let doc_body =
    Responses.build_request
      ~config:media_capable_config
      ~messages:
        [ msg
            User
            [ Document
                { media_type = "application/pdf"
                ; source = Types.File_id "file_abc123"
                }
            ; Document
                { media_type = "application/pdf"
                ; source = Types.Url "https://example.invalid/doc.pdf"
                }
            ]
        ]
      ()
    |> Yojson.Safe.from_string
  in
  let doc_parts =
    member "input" doc_body |> to_list |> List.hd |> member "content" |> to_list
  in
  check_int "responses document reference parts" 2 (List.length doc_parts);
  let file_id_part = List.nth doc_parts 0 in
  check_string "responses file_id type" "input_file"
    (member "type" file_id_part |> to_string);
  check_string "responses file_id value" "file_abc123"
    (member "file_id" file_id_part |> to_string);
  let file_url_part = List.nth doc_parts 1 in
  check_string "responses file_url type" "input_file"
    (member "type" file_url_part |> to_string);
  check_string "responses file_url value" "https://example.invalid/doc.pdf"
    (member "file_url" file_url_part |> to_string);
  expect_invalid_arg "responses audio file_id" (fun () ->
    Responses.build_request
      ~config:media_capable_config
      ~messages:
        [ msg
            User
            [ Audio
                { media_type = "audio/wav"
                ; source = Types.File_id "file_abc123"
                }
            ]
        ]
      ()
    |> ignore);
  expect_invalid_arg "responses audio url" (fun () ->
    Responses.build_request
      ~config:media_capable_config
      ~messages:
        [ msg
            User
            [ Audio
                { media_type = "audio/wav"
                ; source = Types.Url "https://example.invalid/clip.wav"
                }
            ]
        ]
      ()
    |> ignore)
;;

let test_user_text_projection () =
  let project blocks =
    Serialize.openai_messages_of_message (msg User blocks)
    |> only "one user message" |> member "content" |> to_string
  in
  check_string "empty Text is still a message" "" (project [ Text "" ]);
  let blocks =
    [ Text "a\000b"; Thinking { signature = None; content = "mid" }
    ; Text "\255끝"; RedactedThinking "omitted" ]
  in
  check_string "block order, separator and UTF-8 repair" "a b\nmid\n�끝" (project blocks)
;;

let test_openai_user_messages_reject_tool_result_and_drop_empty () =
  let user =
    msg
      User
      [ Text "first"
      ; Text "second"
      ; ToolResult
          { tool_use_id = "call-1"
          ; content = "42"
          ; outcome = Tool_succeeded
          ; json = None
          ; content_blocks = None
          }
      ]
  in
  Alcotest.check_raises
    "ToolResult requires role Tool"
    (Invalid_argument
       "Backend_openai_serialize.openai_messages_of_message: ToolResult requires role \
        tool")
    (fun () -> ignore (Serialize.openai_messages_of_message user));
  List.iter
    (fun role ->
       Alcotest.check_raises
         "ToolResult rejected outside role Tool"
         (Invalid_argument
            "Backend_openai_serialize.openai_messages_of_message: ToolResult requires \
             role tool")
         (fun () ->
            ignore
              (Serialize.openai_messages_of_message
                 { user with
                   role
                 ; content =
                     List.filter
                       (function
                         | ToolResult _ -> true
                         | Text _
                         | Thinking _
                         | ReasoningDetails _
                         | RedactedThinking _
                         | ToolUse _
                         | Image _
                         | Document _
                         | ToolReference _ | Audio _ -> false)
                       user.content
                 })))
    [ Assistant; System ];
  let empty_user =
    Serialize.openai_messages_of_message
      (msg User [ Thinking { signature = None; content = "x" } ])
  in
  check_int "empty user drops message" 0 (List.length empty_user)
;;

(* Wire-level adjacency for a nudged tool turn: the internal shape is
   [assistant(tool_calls); tool(ToolResult); user(Text nudge)] and it must
   serialize without interleaving user text before the tool response. *)
let test_wire_adjacency_nudged_tool_turn () =
  let turn =
    [ msg Assistant [ ToolUse { id = "call-9"; name = "f"; input = `Null } ]
    ; msg
        Tool
        [ ToolResult
            { tool_use_id = "call-9"
            ; content = "ok"
            ; outcome = Tool_succeeded
            ; json = None
            ; content_blocks = None
            }
        ]
    ; msg User [ Text "nudge: try a different tool" ]
    ]
  in
  let wire = List.concat_map Serialize.openai_messages_of_message turn in
  let roles = List.map (fun m -> member "role" m |> to_string) wire in
  Alcotest.(check (list string))
    "tool responses stay adjacent to tool_calls"
    [ "assistant"; "tool"; "user" ]
    roles
;;

let test_user_multimodal_preserve_and_visual_first () =
  let content =
    [ Text "caption"
    ; Image { media_type = "image/jpeg"; source = Types.Base64 "jpeg" }
    ]
  in
  let openai = Serialize.openai_messages_of_message (msg User content) |> only "openai" in
  let openai_parts = member "content" openai |> as_list "openai content" in
  check_string
    "openai preserves text first"
    "text"
    (List.nth openai_parts 0 |> member "type" |> to_string);
  let ollama =
    ollama_messages ~supports_image_input:true [ msg User content ] |> only "ollama"
  in
  (* Ollama native /api/chat requires content to be a plain string and places
     base64 image payloads in a separate images array. *)
  check_string "ollama content is string" "caption" (member "content" ollama |> to_string);
  let images = member "images" ollama |> as_list "ollama images" in
  check_int "ollama images count" 1 (List.length images);
  check_string "ollama image payload" "jpeg" (List.nth images 0 |> to_string)
;;

let test_ollama_native_multimodal_variants () =
  (* Image-only user message: content is an empty string, images carries the payload. *)
  let image_only =
    ollama_messages
      ~supports_image_input:true
      [ msg
          User
          [ Image { media_type = "image/png"; source = Types.Base64 "png1" }
          ]
      ]
    |> only "ollama"
  in
  check_string "image-only content empty" "" (member "content" image_only |> to_string);
  let images = member "images" image_only |> as_list "image-only images" in
  check_int "image-only images count" 1 (List.length images);
  check_string "image-only payload" "png1" (List.nth images 0 |> to_string);
  (* Audio is not supported by Ollama native /api/chat and must fail closed
     as a typed Error instead of being silently dropped. *)
  let caps = Capabilities.default_capabilities in
  Alcotest.(check bool)
    "ollama audio input fails closed as typed Error"
    true
    (Result.is_error
       (Serialize.ollama_messages_of_history
          ~modality_priority:caps.modality_priority
          ~supports_image_input:false
          ~supports_document_input:caps.supports_document_input
          [ msg
              User
              [ Audio { media_type = "audio/wav"; source = Types.Base64 "wav1" }
              ]
          ]));
  (* Mixed text + image preserves text in content and the payload in images. *)
  let mixed =
    ollama_messages
      ~supports_image_input:true
      [ msg
          User
          [ Text "describe these"
          ; Image { media_type = "image/png"; source = Types.Base64 "png2" }
          ]
      ]
    |> only "ollama"
  in
  check_string "mixed content" "describe these" (member "content" mixed |> to_string);
  let mixed_images = member "images" mixed |> as_list "mixed images" in
  check_int "mixed images count" 1 (List.length mixed_images);
  check_string "mixed first image" "png2" (List.nth mixed_images 0 |> to_string)
;;

let test_assistant_tool_calls_openai_ollama_and_glm () =
  let assistant =
    msg
      Assistant
      [ ToolUse { id = "call-1"; name = "lookup"; input = `Assoc [ "q", `String "x" ] } ]
  in
  let openai = Serialize.openai_messages_of_message assistant |> only "openai" in
  check_string "assistant role" "assistant" (member "role" openai |> to_string);
  Alcotest.(check bool) "openai content null" true (member "content" openai = `Null);
  let call = member "tool_calls" openai |> as_list "tool_calls" |> only "tool_call" in
  check_string
    "openai arguments string"
    {|{"q":"x"}|}
    (member "function" call |> member "arguments" |> to_string);
  let ollama =
    ollama_messages ~supports_image_input:false [ assistant ] |> only "ollama"
  in
  let ollama_call =
    member "tool_calls" ollama |> as_list "ollama tool_calls" |> only "tool_call"
  in
  check_string
    "ollama arguments raw json"
    "x"
    (member "function" ollama_call |> member "arguments" |> member "q" |> to_string);
  let replay_assistant =
    msg
      Assistant
      [ Thinking { signature = None; content = "because" }
      ; ToolUse { id = "call-2"; name = "lookup"; input = `Assoc [ "q", `String "y" ] }
      ]
  in
  let replay_dialect =
    Reasoning_dialect.of_capabilities
      { Capabilities.openai_compat_chat_extended_capabilities with
        thinking_control_format = Capabilities.Thinking_object
      }
  in
  let replay_null =
    render_single_dialect_message
      ~assistant_tool_content_format:Capability_vocab.Assistant_tool_content_null
      replay_dialect
      replay_assistant
    |> only "replay null"
  in
  Alcotest.(check bool)
    "reasoning replay keeps null content when capability says null"
    true
    (member "content" replay_null = `Null);
  check_string
    "reasoning replay still emits reasoning_content"
    "because"
    (member "reasoning_content" replay_null |> to_string);
  let replay_empty =
    render_single_dialect_message
      ~assistant_tool_content_format:Capability_vocab.Assistant_tool_content_empty_string
      replay_dialect
      replay_assistant
    |> only "replay empty"
  in
  check_string
    "reasoning replay emits empty content when capability says empty string"
    ""
    (member "content" replay_empty |> to_string);
  check_string
    "empty-string capability still emits reasoning_content"
    "because"
    (member "reasoning_content" replay_empty |> to_string);
  let glm_dialect =
    { Reasoning_dialect.default with replay_policy = All_assistant_messages }
  in
  let glm =
    render_single_dialect_message
      ~assistant_tool_content_format:Capability_vocab.Assistant_tool_content_empty_string
      glm_dialect
      (msg
         Assistant
         [ Text "answer"; Thinking { signature = None; content = "because" } ])
    |> only "glm"
  in
  check_string "glm content" "answer" (member "content" glm |> to_string);
  check_string "glm reasoning" "because" (member "reasoning_content" glm |> to_string)
;;

let test_system_and_tool_role_messages () =
  let system =
    Serialize.openai_messages_of_message (msg System [ Text "sys" ]) |> only "system"
  in
  check_string "system role" "system" (member "role" system |> to_string);
  check_string "system content" "sys" (member "content" system |> to_string);
  let tool =
    Serialize.openai_messages_of_message
      (msg
         Tool
         [ ToolResult
             { tool_use_id = "call-2"
             ; content = "ok"
             ; outcome = Tool_succeeded
             ; json = None
             ; content_blocks = None
             }
         ])
    |> only "tool"
  in
  check_string "tool role" "tool" (member "role" tool |> to_string);
  check_string "tool call id" "call-2" (member "tool_call_id" tool |> to_string);
  Alcotest.check_raises
    "Tool role requires ToolResult"
    (Invalid_argument
       "Backend_openai_serialize.openai_messages_of_message: role tool requires one or \
        more ToolResult blocks and no other content")
    (fun () ->
       ignore (Serialize.openai_messages_of_message (msg Tool [ Text "invalid" ])))
;;

let test_kimi_replay_trace_preserves_all_historical_reasoning () =
  let messages =
    [ msg
        Assistant
        [ Thinking { signature = None; content = "k-thought:tool" }
        ; ToolUse { id = "call-k"; name = "lookup"; input = `Assoc [] }
        ]
    ; msg
        Tool
        [ ToolResult
            { tool_use_id = "call-k"
            ; content = "ok"
            ; outcome = Tool_succeeded
            ; json = None
            ; content_blocks = None
            }
        ]
    ; msg
        Assistant
        [ Thinking { signature = None; content = "k-thought:plain" }; Text "visible" ]
    ]
  in
  let kimi_dialect = Reasoning_dialect.of_capabilities Capabilities.kimi_capabilities in
  let wire = dialect_messages_of_history kimi_dialect messages in
  check_string
    "tool-turn reasoning preserved"
    "k-thought:tool"
    (List.nth wire 0 |> member "reasoning_content" |> to_string);
  check_string
    "plain-turn reasoning preserved"
    "k-thought:plain"
    (List.nth wire 2 |> member "reasoning_content" |> to_string);
  check_string
    "plain visible content"
    "visible"
    (List.nth wire 2 |> member "content" |> to_string)
;;

let test_tool_choice_and_tool_schema_conversion () =
  check_string
    "auto"
    "\"auto\""
    (Serialize.tool_choice_to_openai_json Auto |> Yojson.Safe.to_string);
  check_string
    "required"
    "\"required\""
    (Serialize.tool_choice_to_openai_json Any |> Yojson.Safe.to_string);
  check_string
    "none"
    "\"none\""
    (Serialize.tool_choice_to_openai_json None_ |> Yojson.Safe.to_string);
  let tool_choice = Serialize.tool_choice_to_openai_json (Tool "lookup") in
  check_string
    "tool choice name"
    "lookup"
    (member "function" tool_choice |> member "name" |> to_string);
  let schema = `Assoc [ "type", `String "object" ] in
  let with_input_schema =
    Serialize.build_openai_tool_json
      (`Assoc
          [ "name", `String "direct"; "description", `String "d"; "input_schema", schema ])
  in
  check_string
    "input_schema passes through"
    "object"
    (member "function" with_input_schema
     |> member "parameters"
     |> member "type"
     |> to_string);
  let provider_shaped =
    Serialize.build_openai_tool_json
      (`Assoc
          [ "name", `String "provider"
          ; "description", `String "d"
          ; "parameters", schema
          ; "strict", `Bool true
          ])
  in
  check_bool
    "provider-shaped strict passes through"
    true
    (member "function" provider_shaped |> member "strict" |> Yojson.Safe.Util.to_bool);
  Alcotest.check_raises
    "legacy parameter list rejected"
    (Invalid_argument
       "Backend_openai_serialize.tool_definition_of_json: parameters must be a JSON \
        object")
    (fun () ->
       ignore
         (Serialize.build_openai_tool_json
            (`Assoc
                [ "name", `String "legacy"
                ; "description", `String "invalid parameter shape"
                ; "parameters", `List [ `Assoc [ "name", `String "city" ] ]
                ])));
  Alcotest.check_raises
    "non-object tool rejected"
    (Invalid_argument
       "Backend_openai_serialize.tool_definition_of_json: tool must be a JSON object")
    (fun () -> ignore (Serialize.build_openai_tool_json (`String "raw")))
;;

let ignored_blocks : content_block list =
  [ Thinking { signature = None; content = "   " }
  ; RedactedThinking "hidden"
  ; Image { media_type = "image/png"; source = Types.Base64 "img" }
  ; Document { media_type = "application/pdf"; source = Types.Base64 "doc" }
  ; Audio { media_type = "wav"; source = Types.Base64 "aud" }
  ]
;;

let test_serializer_ignored_block_variants () =
  check_int
    "openai tool_calls ignores non-tool blocks"
    0
    (Serialize.tool_calls_to_openai_json ignored_blocks |> List.length);
  let ollama_blocks =
    (* Documents are excluded here because the Ollama native wire has no
       document part and rejects them at admission (agent-core boundary); this case is
       about tool-call blocks, and the rejection has its own coverage in
       [test_ollama_native_multimodal_variants]. *)
    List.filter
      (function
        | ToolResult _ | Document _ -> false
        | Text _
        | Thinking _
        | ReasoningDetails _
        | RedactedThinking _
        | ToolUse _
        | ToolReference _
        | Image _
        | Audio _ -> true)
      ignored_blocks
  in
  let ollama =
    ollama_messages ~supports_image_input:true [ msg Assistant ollama_blocks ]
    |> only "ollama"
  in
  Alcotest.(check bool)
    "ollama has no tool_calls"
    true
    (member "tool_calls" ollama = `Null);
  let assistant =
    Serialize.openai_messages_of_message (msg Assistant ignored_blocks)
    |> only "assistant"
  in
  check_string "assistant content is empty" "" (member "content" assistant |> to_string);
  Alcotest.(check bool)
    "assistant has no tool_calls"
    true
    (member "tool_calls" assistant = `Null);
  let glm_dialect =
    { Reasoning_dialect.default with replay_policy = All_assistant_messages }
  in
  let glm =
    render_single_dialect_message
      glm_dialect
      (msg Assistant [ Thinking { signature = None; content = "   " } ])
  in
  check_int "blank reasoning-only assistant removed" 0 (List.length glm)
;;

(* Two encoders take a [tool_schema] to JSON and only one of them may be put on
   the wire. [Agent_core.Tool.wire_json_of_schema] emits exactly one parameter field;
   [Types.tool_schema_to_json] is the storage encoding and always emits
   "parameters" as a list of parameter objects, plus "input_schema" when the
   schema carries one. Neither of its two shapes is admissible here.

   A caller that reaches for the storage encoder gets a request that dies
   inside [tool_definition_of_json] and surfaces as a provider rejection, which
   reads like a quota or transport refusal. That is how it reached main in
   keeper_capability_probe (masc#28444, fixed the same day it was first run
   against a live provider). *)
let test_wire_encoder_is_the_admissible_one () =
  let authoritative =
    `Assoc
      [ "type", `String "object"
      ; "properties", `Assoc [ "city", `Assoc [ "type", `String "string" ] ]
      ; "required", `List [ `String "city" ]
      ]
  in
  let with_input_schema =
    match
      Types.tool_schema_of_input_schema
        ~name:"lookup"
        ~description:"d"
        ~input_schema:authoritative
        ()
    with
    | Ok schema -> schema
    | Error detail -> Alcotest.fail detail
  in
  let wire = Serialize.build_openai_tool_json (Agent_core.Tool.wire_json_of_schema with_input_schema) in
  check_string
    "authoritative schema reaches the provider verbatim"
    "city"
    (member "function" wire
     |> member "parameters"
     |> member "required"
     |> Yojson.Safe.Util.to_list
     |> List.hd
     |> to_string);
  Alcotest.check_raises
    "storage encoder emits both fields and is rejected"
    (Invalid_argument
       "Backend_openai_serialize.tool_definition_of_json: input_schema and parameters \
        are mutually exclusive")
    (fun () ->
       ignore
         (Serialize.build_openai_tool_json (Types.tool_schema_to_json with_input_schema)
          : Yojson.Safe.t));
  (* The other half of the storage encoder's output: with no authoritative
     schema it emits "parameters" as a list, which the backend rejects for a
     different reason. There is no input for which it is admissible. *)
  let derived =
    Types.tool_schema_of_params
      ~name:"derived"
      ~description:"d"
      ~parameters:
        [ { Types.name = "city"
          ; description = "target"
          ; param_type = Types.String
          ; required = true
          }
        ]
      ()
  in
  let derived_wire = Serialize.build_openai_tool_json (Agent_core.Tool.wire_json_of_schema derived) in
  check_string
    "derived schema is an object"
    "object"
    (member "function" derived_wire |> member "parameters" |> member "type" |> to_string);
  Alcotest.check_raises
    "storage encoder emits a parameter list and is rejected"
    (Invalid_argument
       "Backend_openai_serialize.tool_definition_of_json: parameters must be a JSON \
        object")
    (fun () ->
       ignore
         (Serialize.build_openai_tool_json (Types.tool_schema_to_json derived)
          : Yojson.Safe.t))
;;

let test_parallel_tool_calls_fields () =
  (* SSOT for the parallel-tool-call wire field: emitted only to disable, and
     only when tools are present. *)
  let fields ~disable ~tools =
    Serialize.parallel_tool_calls_fields ~disable_parallel:disable ~tools_present:tools
  in
  check_int
    "disable + tools -> one field"
    1
    (List.length (fields ~disable:true ~tools:true));
  check_int
    "disable + no tools -> empty"
    0
    (List.length (fields ~disable:true ~tools:false));
  check_int "not disabled -> empty" 0 (List.length (fields ~disable:false ~tools:true));
  match fields ~disable:true ~tools:true with
  | [ ("parallel_tool_calls", `Bool false) ] -> ()
  | _ -> Alcotest.fail "expected parallel_tool_calls:false singleton"
;;

let test_tool_schema_rejects_invalid_current_shape () =
  Alcotest.check_raises
    "mistyped name rejected"
    (Invalid_argument
       "Backend_openai_serialize.tool_definition_of_json: name must be a string")
    (fun () ->
       ignore
         (Serialize.build_openai_tool_json
            (`Assoc
                [ "name", `Int 1; "description", `String ""; "input_schema", `Assoc [] ])));
  Alcotest.check_raises
    "competing schema authorities rejected"
    (Invalid_argument
       "Backend_openai_serialize.tool_definition_of_json: input_schema and parameters \
        are mutually exclusive")
    (fun () ->
       ignore
         (Serialize.build_openai_tool_json
            (`Assoc
                [ "name", `String "tool"
                ; "description", `String ""
                ; "input_schema", `Assoc []
                ; "parameters", `Assoc []
                ])))
;;

(* Provider account charges must survive both full responses and the final
   usage-only SSE chunk, through event projection and final accumulation. *)
let test_reported_openai_cost_reaches_sync_and_stream_usage () =
  let cases =
    [ Some (`Float 0.0123), Some 0.0123
    ; Some (`Int 0), Some 0.0
    ; Some (`Int 2), Some 2.0
    ; Some (`Intlit "100000000000000000000"), Some 1e20
    ; Some (`Float (-1.0)), None
    ; Some (`String "0.0123"), None
    ; Some `Null, None
    ; None, None ] in
  let usage_fields cost =
    [ "prompt_tokens", `Int 12; "completion_tokens", `Int 4;
      "prompt_tokens_details", `Assoc ["cached_tokens", `Int 3] ]
    @ (match cost with None -> [] | Some value -> ["cost", value]) in
  List.iter (fun (cost, expected) ->
    let usage = `Assoc (usage_fields cost) in
    let response = `Assoc
      [ "id", `String "cost-proof"; "model", `String "gpt-4o-mini";
        "choices", `List [`Assoc ["message", `Assoc ["role", `String "assistant";
          "content", `String "ok"]; "finish_reason", `String "stop"]];
        "usage", usage ] in
    let sync = match Parse.parse_openai_response_result_json response with
      | Ok response -> Option.get response.usage
      | Error _ -> Alcotest.fail "actual synchronous response must parse" in
    Alcotest.(check (option (float 1e-9))) "sync retains the reported charge" expected sync.cost_usd;
    let state = Streaming.create_openai_stream_state () in
    let acc = Complete_stream_acc.create_stream_acc () in
    let feed raw =
      let parsed = Openai_wire.parse_openai_sse_chunk
          ~streaming_reasoning:Reasoning_dialect.No_streaming_reasoning raw in
      let events, _ = Streaming.openai_sse_parse_result_to_events state parsed in
      List.iter (Complete_stream_acc.accumulate_event acc) events in
    feed {|{"id":"cost-proof","model":"gpt-4o-mini","choices":[{"delta":{"content":"ok"},"finish_reason":"stop"}]}|};
    feed (Yojson.Safe.to_string (`Assoc ["id", `String "cost-proof";
      "model", `String "gpt-4o-mini"; "choices", `List []; "usage", usage]));
    (* A later usage delta omitting cost must not erase a reported charge. *)
    feed (Yojson.Safe.to_string (`Assoc ["id", `String "cost-proof";
      "model", `String "gpt-4o-mini"; "choices", `List [];
      "usage", `Assoc (usage_fields None)]));
    feed "[DONE]";
    let streamed = match Complete_stream_acc.finalize_stream_acc acc with
      | Ok response -> Option.get response.usage
      | Error _ -> Alcotest.fail "actual SSE event accumulation must complete" in
    Alcotest.(check (option (float 1e-9))) "stream retains the same charge" expected streamed.cost_usd;
    check_int "shared streaming usage parser keeps cached tokens" 3 streamed.cache_read_input_tokens;
    (match expected with
     | None -> ()
     | Some _ ->
       let source = Pricing.of_catalog ~catalog:None
           ~provider:(Model_catalog.Anonymous_wire OpenAI_compat) in
       let priced = Pricing.annotate_usage_cost ~source ~model_id:"gpt-4o-mini" streamed in
       Alcotest.(check (option (float 1e-9))) "catalog pricing cannot overwrite reported cost or zero"
         expected priced.cost_usd)) cases;
  List.iter (fun cost ->
    let usage = Option.get (Parse.usage_of_openai_json
      (`Assoc ["usage", `Assoc ["cost", `Float cost]])) in
    Alcotest.(check (option (float 0.))) "nonfinite charge remains unknown" None usage.cost_usd)
    [Float.nan; Float.infinity; Float.neg_infinity];
  check_bool "missing usage remains absent" true
    (Option.is_none (Parse.usage_of_openai_json (`Assoc [])))
;;

let test_partial_stream_usage_preserves_counter_presence () =
  let run ~terminal_usage updates =
    let state = Streaming.create_openai_stream_state () in
    let acc = Complete_stream_acc.create_stream_acc () in
    let feed raw =
      let parsed = Openai_wire.parse_openai_sse_chunk
          ~streaming_reasoning:Reasoning_dialect.No_streaming_reasoning raw in
      let events, _ = Streaming.openai_sse_parse_result_to_events state parsed in
      List.iter (Complete_stream_acc.accumulate_event acc) events
    in
    feed (Yojson.Safe.to_string (`Assoc ["id", `String "partial";
      "model", `String "fixture"; "choices", `List [`Assoc
        ["delta", `Assoc ["content", `String "ok"];
         "finish_reason", (if terminal_usage then `Null else `String "stop")]]]));
    List.iteri (fun i usage ->
      let choices = if terminal_usage && i = List.length updates - 1 then
        [`Assoc ["delta", `Assoc []; "finish_reason", `String "stop"]]
        else [] in
      feed (Yojson.Safe.to_string (`Assoc ["id", `String "partial";
        "model", `String "fixture"; "choices", `List choices; "usage", usage]))) updates;
    feed "[DONE]";
    match Complete_stream_acc.finalize_stream_acc acc with
    | Ok response -> Option.get response.usage
    | Error _ -> Alcotest.fail "partial usage stream must complete"
  in
  let initial = `Assoc ["prompt_tokens", `Int 12; "completion_tokens", `Int 4;
      "prompt_tokens_details", `Assoc ["cached_tokens", `Int 3]] in
  List.iter (fun terminal_usage ->
    let usage = run ~terminal_usage [initial; `Assoc ["cost", `Float 0.0123]] in
    check_int "charge-only update preserves input" 12 usage.input_tokens;
    check_int "charge-only update preserves output" 4 usage.output_tokens;
    check_int "charge-only update preserves cache" 3 usage.cache_read_input_tokens;
    Alcotest.(check (option (float 1e-9))) "charge retained" (Some 0.0123) usage.cost_usd;
    let usage = run ~terminal_usage
        [initial; `Assoc ["cost", `Int 0]; `Assoc ["output_tokens", `Int 0]] in
    check_int "explicit zero replaces output" 0 usage.output_tokens;
    check_int "output-only update preserves input" 12 usage.input_tokens;
    check_int "output-only update preserves cache" 3 usage.cache_read_input_tokens;
    Alcotest.(check (option (float 0.))) "absent charge preserves explicit zero" (Some 0.) usage.cost_usd
  ) [false; true];
  let delta = Option.get (Parse.delta_usage_of_openai_json
      (`Assoc ["usage", `Assoc ["input_tokens", `Int 7;
        "prompt_cache_hit_tokens", `Int 0]])) in
  Alcotest.(check (option int)) "input alias present" (Some 7) delta.input_tokens;
  Alcotest.(check (option int)) "cache zero present" (Some 0) delta.cache_read_input_tokens;
  Alcotest.(check (option int)) "missing output absent" None delta.output_tokens;
  Alcotest.(check (option int)) "unreported cache creation absent" None delta.cache_creation_input_tokens
;;

let test_usage_openai_fallbacks () =
  let usage =
    Parse.usage_of_openai_json
      (`Assoc
          [ ( "usage"
            , `Assoc
                [ "input_tokens", `Int 11
                ; "output_tokens", `Int 5
                ; "prompt_cache_hit_tokens", `Int 4
                ] )
          ])
  in
  (match usage with
   | Some u ->
     check_int "input" 11 u.input_tokens;
     check_int "output" 5 u.output_tokens;
     check_int "cache read" 4 u.cache_read_input_tokens
   | None -> Alcotest.fail "expected usage");
  let usage =
    Parse.usage_of_openai_json
      (`Assoc
          [ ( "usage"
            , `Assoc
                [ "prompt_tokens", `Int 7
                ; "completion_tokens", `Int 3
                ; "prompt_tokens_details", `Assoc [ "cached_tokens", `Int 2 ]
                ] )
          ])
  in
  match usage with
  | Some u ->
    check_int "prompt" 7 u.input_tokens;
    check_int "completion" 3 u.output_tokens;
    check_int "details cache" 2 u.cache_read_input_tokens
  | None -> Alcotest.fail "expected usage with details"
;;

let test_usage_cache_write_reasoning_and_upstream_provider () =
  let json =
    `Assoc
      [ "id", `String "gen-or-1"
      ; "model", `String "anthropic/claude-opus-5"
      ; "provider", `String "Anthropic"
      ; ( "choices"
        , `List
            [ `Assoc
                [ "finish_reason", `String "stop"
                ; "message", `Assoc [ "role", `String "assistant"; "content", `String "ok" ]
                ]
            ] )
      ; ( "usage"
        , `Assoc
            [ "prompt_tokens", `Int 1000
            ; "completion_tokens", `Int 250
            ; ( "prompt_tokens_details"
              , `Assoc [ "cached_tokens", `Int 600; "cache_write_tokens", `Int 300 ] )
            ; "completion_tokens_details", `Assoc [ "reasoning_tokens", `Int 120 ]
            ] )
      ]
  in
  (match Parse.delta_usage_of_openai_json json with
   | Some d ->
     Alcotest.(check (option int)) "delta input" (Some 1000) d.input_tokens;
     Alcotest.(check (option int)) "delta output" (Some 250) d.output_tokens;
     Alcotest.(check (option int)) "delta cache_read" (Some 600) d.cache_read_input_tokens;
     Alcotest.(check (option int))
       "delta cache_write"
       (Some 300)
       d.cache_creation_input_tokens;
     Alcotest.(check (option int)) "delta reasoning" (Some 120) d.reasoning_tokens
   | None -> Alcotest.fail "expected delta usage");
  let resp = parse_ok json in
  (match resp.usage with
   | Some u ->
     check_int "sync cache_write" 300 u.cache_creation_input_tokens;
     check_int "sync cache_read" 600 u.cache_read_input_tokens
   | None -> Alcotest.fail "expected sync usage");
  (match resp.telemetry with
   | Some tel ->
     Alcotest.(check (option int)) "sync reasoning_tokens" (Some 120) tel.reasoning_tokens;
     Alcotest.(check (option string))
       "sync upstream_provider"
       (Some "Anthropic")
       tel.upstream_provider
   | None -> Alcotest.fail "expected sync telemetry");
  (* Absent or blank top-level provider and absent details stay None without failing. *)
  let minimal =
    parse_ok
      (`Assoc
          [ "id", `String "chatcmpl-plain"
          ; "model", `String "gpt-5.5"
          ; "provider", `String "   "
          ; ( "choices"
            , `List
                [ `Assoc
                    [ "finish_reason", `String "stop"
                    ; "message", `Assoc [ "role", `String "assistant"; "content", `String "hi" ]
                    ]
                ] )
          ; "usage", `Assoc [ "prompt_tokens", `Int 10; "completion_tokens", `Int 4 ]
          ])
  in
  (match minimal.usage with
   | Some u -> check_int "absent cache_write defaults to 0" 0 u.cache_creation_input_tokens
   | None -> Alcotest.fail "expected minimal usage");
  match minimal.telemetry with
  | Some tel ->
    Alcotest.(check (option string)) "blank provider stays None" None tel.upstream_provider;
    Alcotest.(check (option int)) "absent reasoning stays None" None tel.reasoning_tokens
  | None -> ()
;;

let gateway_spend_testable = Alcotest.testable pp_reported_gateway_spend ( = )

let gateway_response opencode =
  `Assoc
    [ "id", `String "chatcmpl-gateway"
    ; "model", `String "deepseek-v4.1-flash"
    ; ( "choices"
      , `List
          [ `Assoc
              [ "finish_reason", `String "stop"
              ; "message", `Assoc [ "role", `String "assistant"; "content", `String "ok" ]
              ]
          ] )
    ; ( "usage"
      , `Assoc
          ([ "prompt_tokens", `Int 37; "completion_tokens", `Int 16; "cost", `Int 0 ]
           @ opencode) )
    ]
;;

let test_parse_gateway_reported_spend () =
  let spend opencode =
    (* Standard JSON cannot encode the non-finite amount tested below. *)
    match Parse.parse_openai_response_result_json (gateway_response opencode) with
    | Ok { telemetry = Some tel; _ } -> tel.reported_gateway_spend
    | Ok { telemetry = None; _ } -> None
    | Error error -> Alcotest.fail (Parse.parse_error_to_string error)
  in
  let expect label expected opencode =
    Alcotest.(check (option gateway_spend_testable)) label expected (spend opencode)
  in
  (* The shape the OpenCode Go gateway returned for one real request. *)
  expect
    "reported values are kept as the gateway sent them"
    (Some
       { Types.billing_source = Some "go-plus"
       ; list_cost_usd = Some 3.03e-05
       ; allowance_usd = Some 3.636e-05
       })
    [ ( "opencode"
      , `Assoc
          [ "billing_source", `String "go-plus"
          ; "list_cost", `Float 3.03e-05
          ; "allowance", `Float 3.636e-05
          ] )
    ];
  expect "no opencode object means no reported spend" None [];
  expect
    "a billing source label this code has never seen is kept as written"
    (Some
       { Types.billing_source = Some "future-plan"
       ; list_cost_usd = None
       ; allowance_usd = None
       })
    [ "opencode", `Assoc [ "billing_source", `String "future-plan" ] ];
  expect
    "a negative amount is dropped alone and the rest stays"
    (Some
       { Types.billing_source = Some "go"
       ; list_cost_usd = Some 0.5
       ; allowance_usd = None
       })
    [ ( "opencode"
      , `Assoc
          [ "billing_source", `String "go"
          ; "list_cost", `Float 0.5
          ; "allowance", `Float (-1.0)
          ] )
    ];
  expect
    "an object with nothing usable is no reported spend"
    None
    [ ( "opencode"
      , `Assoc
          [ "billing_source", `String "  "
          ; "list_cost", `String "x"
          ; "allowance", `Float Float.infinity
          ] )
    ];
  (* The streaming parser reads the same usage object. *)
  match
    Parse.delta_usage_of_openai_json
      (gateway_response [ "opencode", `Assoc [ "billing_source", `String "byok" ] ])
  with
  | Some d ->
    Alcotest.(check (option gateway_spend_testable))
      "the stream usage parser carries it too"
      (Some
         { Types.billing_source = Some "byok"
         ; list_cost_usd = None
         ; allowance_usd = None
         })
      d.gateway_spend
  | None -> Alcotest.fail "expected delta usage"
;;

let test_parse_text_list_reasoning_and_reported_telemetry () =
  let json =
    response_json
      ~content:
        (`List
            [ `Assoc [ "type", `String "text"; "text", `String "hello" ]
            ; `Assoc [ "type", `String "ignored" ]
            ; `String " raw"
            ])
      ~message_fields:[ "reasoning_content", `String "reported reasoning" ]
      ()
  in
  let json =
    match json with
    | `Assoc fields ->
      `Assoc
        (fields
         @ [ ( "usage"
             , `Assoc
                 [ "prompt_tokens", `Int 12
                 ; "completion_tokens", `Int 7
                 ; "completion_tokens_details", `Assoc [ "reasoning_tokens", `Int 5 ]
                 ] )
           ; ( "timings"
             , `Assoc
                 [ "prompt_n", `Int 12
                 ; "prompt_ms", `Float 20.5
                 ; "predicted_n", `Int 7
                 ; "predicted_per_second", `Float 14.0
                 ; "cache_n", `Int 2
                 ] )
           ; "system_fingerprint", `String "fp-test"
           ; "peak_memory_gb", `Float 1.25
           ])
    | _ -> json
  in
  let response = parse_ok json in
  (match response.content with
   | [ Thinking { content = "reported reasoning"; _ }; Text "hello raw" ] -> ()
   | _ -> Alcotest.fail "expected thinking + concatenated text");
  match response.telemetry with
  | Some
      { system_fingerprint = Some fp
      ; timings = Some timings
      ; reasoning_tokens = Some rt
      ; peak_memory_gb = Some peak
      ; _
      } ->
    check_string "fingerprint" "fp-test" fp;
    check_int "reasoning tokens" 5 rt;
    check_float "prompt ms" 20.5 (Option.get timings.prompt_ms);
    check_float "predicted per second" 14.0 (Option.get timings.predicted_per_second);
    check_int "cache_n" 2 (Option.get timings.cache_n);
    check_float "peak" 1.25 peak
  | _ -> Alcotest.fail "expected telemetry"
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

let test_parse_error_default_message () =
  let json = `Assoc [ "error", `Assoc [] ] |> Yojson.Safe.to_string in
  match Parse.parse_openai_response_result json with
  | Error msg ->
    check_string "default error" "Unknown API error" (Parse.parse_error_to_string msg)
  | Ok _ -> Alcotest.fail "expected API error"
;;

let test_empty_context_overflow_keeps_recovery () =
  let empty =
    parse_empty
      (response_json ~content:(`String "")
         ~finish_reason:"model_context_window_exceeded" ())
  in
  check_bool "overflow reason survives empty classification" true
    (empty.stop_reason = ContextWindowExceeded);
  check_bool "existing recovery still receives context overflow" true
    (match Retry.verdict_of_empty_completion
             ~stop_reason:empty.stop_reason ~message:"controlled empty response" with
     | Retry.Empty_overflow _ -> true
     | Retry.Empty_attributed | Retry.Empty_unattributed _ -> false)
;;

let test_empty_unknown_stop_keeps_unattributed_failure () =
  let token = "new_provider_finish" in
  let empty = parse_empty (response_json ~content:(`String "") ~finish_reason:token ()) in
  check_bool "unknown token survives empty classification" true
    (empty.stop_reason = Unknown token);
  match Retry.verdict_of_empty_completion
          ~stop_reason:empty.stop_reason ~message:"controlled empty response" with
  | Retry.Empty_unattributed { token = actual } ->
    check_string "unattributed token remains visible" token actual
  | Retry.Empty_attributed | Retry.Empty_overflow _ ->
    Alcotest.fail "unknown empty turn must remain unattributed"
;;

let test_empty_unmatched_tools_keep_failure () =
  let empty =
    parse_empty (response_json ~content:(`String "") ~finish_reason:"tool_calls" ())
  in
  check_bool "missing tool blocks cannot become a successful empty turn" true
    (empty.stop_reason = UnmatchedToolCalls);
  check_bool "existing empty-turn classifier remains authoritative" true
    (Retry.verdict_of_empty_completion
       ~stop_reason:empty.stop_reason ~message:"controlled empty response"
     = Retry.Empty_attributed)
;;

let test_other_empty_stops_keep_failure () =
  List.iter (fun (finish_reason, expected) ->
    let empty = parse_empty (response_json ~content:(`String "") ~finish_reason ()) in
    check_bool "other empty stop remains classified" true (empty.stop_reason = expected))
    [ "stop", EndTurn; "stop_sequence", StopSequence
    ; "pause_turn", PauseTurn; "compaction", Compaction ]
;;

let test_content_free_policy_and_truncation_remain_responses () =
  List.iter (fun (finish_reason, expected) ->
    let response = parse_ok (response_json ~content:(`String "") ~finish_reason ()) in
    check_bool "authoritative policy or truncation stop is preserved" true
      (response.stop_reason = expected);
    check_int "no answer content invented" 0 (List.length response.content))
    [ "refusal", Refusal; "length", MaxTokens
    ; "content_filter", ContentFilter; "repetition_truncation", RepetitionTruncation ]
;;

let test_parse_edge_shapes_for_text_and_telemetry () =
  let invalid_fence =
    parse_ok (response_json ~content:(`String "```json\nnot-json\n```") ())
  in
  (match invalid_fence.content with
   | [ Text "```json\nnot-json\n```" ] -> ()
   | _ -> Alcotest.fail "invalid JSON fence should keep original text");
  (* Every content block is malformed (dropped) and whitespace-only
     reasoning_content yields no Thinking block, so the completion is
     all-empty and now fails closed as [Empty_completion] (agent-core boundary) instead
     of the old [Ok content=[]]. The fail-closed payload still carries the
     stop_reason. *)
  let no_text =
    parse_empty
      (response_json
         ~content:
           (`List
               [ `Assoc [ "text", `Int 1 ]; `Assoc [ "type", `String "ignored" ]; `Int 7 ])
         ~message_fields:[ "reasoning_content", `String "  " ]
         ())
  in
  (match no_text.stop_reason with
   | EndTurn -> ()
   | _ ->
     Alcotest.fail "empty completion should preserve the stop finish_reason as EndTurn");
  (* The content has no usable blocks, but the authoritative token cut and
     its telemetry remain a typed response rather than an empty completion. *)
  let telemetry =
    parse_ok
      (`Assoc
          [ "id", `String "chatcmpl-telemetry"
          ; "model", `String "provider-d-test"
          ; ( "choices"
            , `List
                [ `Assoc
                    [ "finish_reason", `String "length"
                    ; "message", `Assoc [ "content", `Assoc [ "unexpected", `Bool true ] ]
                    ]
                ] )
          ; ( "usage"
            , `Assoc
                [ "input_tokens", `Int 11
                ; "output_tokens", `Int 5
                ; "prompt_tps", `Int 22
                ; "generation_tps", `Int 50
                ; "peak_memory", `Int 3
                ] )
          ])
  in
  (match telemetry.stop_reason with
   | MaxTokens -> ()
   | _ -> Alcotest.fail "length should map to MaxTokens");
  match telemetry.telemetry with
  | Some { timings = Some t; peak_memory_gb = Some peak; _ } ->
    check_float "int prompt tps" 22.0 (Option.get t.prompt_per_second);
    check_float "int peak memory" 3.0 peak
  | _ -> Alcotest.fail "expected telemetry from integer rates"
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

let test_cache_session_wire_emission_and_validation () =
  let messages = [ msg User [ Text "hello" ] ] in
  let chat_fields config =
    Backend_openai_request.build_request ~config ~messages ()
    |> Yojson.Safe.from_string
    |> Yojson.Safe.Util.to_assoc
  in
  let responses_fields config =
    Responses.build_request ~config ~messages ()
    |> Yojson.Safe.from_string
    |> Yojson.Safe.Util.to_assoc
  in
  (* OpenRouter emits top-level "session_id" and never "prompt_cache_key". *)
  let or_cfg =
    Provider_config.make
      ~kind:OpenAI_compat
      ~provider_id:"openrouter"
      ~model_id:"anthropic/claude-opus-5"
      ~base_url:"https://openrouter.ai/api/v1"
      ~cache_session_key:"  keeper-trace-123  "
      ()
  in
  let or_body = chat_fields or_cfg in
  check_bool "openrouter emits trimmed session_id" true
    (List.assoc_opt "session_id" or_body = Some (`String "keeper-trace-123"));
  check_bool "openrouter omits prompt_cache_key" false
    (List.mem_assoc "prompt_cache_key" or_body);
  (* OpenAI Chat and Mistral emit "prompt_cache_key" and never "session_id". *)
  List.iter
    (fun (provider_id, model_id, base_url) ->
       let cfg =
         Provider_config.make
           ~kind:OpenAI_compat
           ~provider_id
           ~model_id
           ~base_url
           ~cache_session_key:"keeper-trace-456"
           ()
       in
       let body = chat_fields cfg in
       check_bool (provider_id ^ " emits prompt_cache_key") true
         (List.assoc_opt "prompt_cache_key" body = Some (`String "keeper-trace-456"));
       check_bool (provider_id ^ " omits session_id") false
         (List.mem_assoc "session_id" body))
    [ "openai", "gpt-5.5", "https://api.openai.com/v1"
    ; "mistral", "mistral-large-4", "https://api.mistral.ai/v1"
    ; "glm", "glm-5", "https://api.z.ai/api/paas/v4"
    ; "glm-coding", "glm-5.3-flash", "https://api.z.ai/api/coding/paas/v4"
    ];
  (* OpenAI Responses emits "prompt_cache_key". *)
  let resp_cfg =
    Provider_config.make
      ~kind:OpenAI_compat
      ~provider_id:"openai-responses"
      ~model_id:"gpt-5.6-sol"
      ~base_url:"https://api.openai.com"
      ~request_path:"/v1/responses"
      ~cache_session_key:"keeper-trace-resp"
      ()
  in
  let resp_body = responses_fields resp_cfg in
  check_bool "openai-responses emits prompt_cache_key" true
    (List.assoc_opt "prompt_cache_key" resp_body = Some (`String "keeper-trace-resp"));
  check_bool "openai-responses omits session_id" false
    (List.mem_assoc "session_id" resp_body);
  (* Providers with No_cache_session_wire and anonymous endpoints emit neither key. *)
  List.iter
    (fun (label, provider_id, kind) ->
       let cfg =
         Provider_config.make
           ~kind
           ?provider_id
           ~model_id:"m"
           ~base_url:"https://example.invalid"
           ~cache_session_key:"keeper-trace-unused"
           ()
       in
       let body = chat_fields cfg in
       check_bool (label ^ " omits session_id") false (List.mem_assoc "session_id" body);
       check_bool (label ^ " omits prompt_cache_key") false
         (List.mem_assoc "prompt_cache_key" body))
    [ "deepseek", Some "deepseek", Provider_config.OpenAI_compat
    ; "xai", Some "xai", Provider_config.OpenAI_compat
    ; "anonymous", None, Provider_config.OpenAI_compat
    ];
  (* Blank and >256-byte keys are omitted; exact 256-byte key is emitted. *)
  let key_256 = String.make 256 'k' in
  let key_257 = String.make 257 'k' in
  let or_256 = chat_fields { or_cfg with cache_session_key = Some key_256 } in
  check_bool "256-byte session_id emitted" true
    (List.assoc_opt "session_id" or_256 = Some (`String key_256));
  List.iter
    (fun (label, cache_session_key) ->
       let body = chat_fields { or_cfg with cache_session_key } in
       check_bool (label ^ " omits session_id") false (List.mem_assoc "session_id" body);
       let rbody = responses_fields { resp_cfg with cache_session_key } in
       check_bool (label ^ " omits prompt_cache_key") false
         (List.mem_assoc "prompt_cache_key" rbody))
    [ "none", None; "blank", Some "   \t "; "over-256", Some key_257 ]
;;

let test_responses_developer_carrier_and_explicit_cache_opt_out () =
  let messages = [ msg User [ Text "hello" ] ] in
  let responses_json config =
    Responses.build_request ~config ~messages () |> Yojson.Safe.from_string
  in
  let sol_cfg =
    Provider_config.make
      ~kind:OpenAI_compat
      ~provider_id:"openai-responses"
      ~model_id:"gpt-5.6-sol"
      ~base_url:"https://api.openai.com"
      ~request_path:"/v1/responses"
      ~system_prompt:"You are concise."
      ~cache_system_prompt:true
      ()
  in
  (* Declared GPT-5.6+ Responses row with no previous_response_id prepends a
     developer message at input[0], omits top-level instructions, and omits
     prompt_cache_options when cache_system_prompt = true. *)
  let warm = responses_json sol_cfg in
  let warm_fields = Yojson.Safe.Util.to_assoc warm in
  check_bool "developer carrier omits top-level instructions" false
    (List.mem_assoc "instructions" warm_fields);
  check_bool "cache_system_prompt=true omits prompt_cache_options" false
    (List.mem_assoc "prompt_cache_options" warm_fields);
  let warm_input = member "input" warm |> to_list in
  check_int "input has developer + user items" 2 (List.length warm_input);
  let dev_item = List.nth warm_input 0 in
  check_string "input[0] role is developer" "developer" (member "role" dev_item |> to_string);
  (match member "content" dev_item |> to_list with
   | [ part ] ->
     check_string "developer part type" "input_text" (member "type" part |> to_string);
     check_string "developer part text" "You are concise." (member "text" part |> to_string)
   | _ -> Alcotest.fail "expected single input_text part in developer item");
  check_string "input[1] role is user" "user"
    (List.nth warm_input 1 |> member "role" |> to_string);
  (* When previous_response_id is present, Responses falls back to top-level
     instructions and never prepends a developer message into input. *)
  let chained =
    responses_json { sol_cfg with previous_response_id = Some "resp_prev_9" }
  in
  check_string "previous_response_id keeps top-level instructions" "You are concise."
    (member "instructions" chained |> to_string);
  let chained_input = member "input" chained |> to_list in
  check_int "chained input keeps user item only" 1 (List.length chained_input);
  check_string "chained input[0] is user" "user"
    (List.nth chained_input 0 |> member "role" |> to_string);
  (* When cache_system_prompt = false on a row declaring
     supports_explicit_cache_opt_out, emit prompt_cache_options = {mode:"explicit"}. *)
  let one_shot = responses_json { sol_cfg with cache_system_prompt = false } in
  check_string "1-shot opt-out sets explicit mode" "explicit"
    (member "prompt_cache_options" one_shot |> member "mode" |> to_string);
  (* Blank system_prompt omits both developer item and instructions. *)
  let blank_sys = responses_json { sol_cfg with system_prompt = Some "   " } in
  check_bool "blank system prompt omits instructions" false
    (List.mem_assoc "instructions" (Yojson.Safe.Util.to_assoc blank_sys));
  check_int "blank system prompt adds no developer item" 1
    (member "input" blank_sys |> to_list |> List.length);
  (* Non-declared Responses model stays byte-identical: keeps top-level
     instructions and never emits prompt_cache_options. *)
  let legacy_cfg =
    Provider_config.make
      ~kind:OpenAI_compat
      ~model_id:"gpt-5.5"
      ~base_url:"https://api.openai.com"
      ~request_path:"/v1/responses"
      ~system_prompt:"Legacy system."
      ~cache_system_prompt:false
      ()
  in
  let legacy = responses_json legacy_cfg in
  let legacy_fields = Yojson.Safe.Util.to_assoc legacy in
  check_string "non-declared Responses keeps instructions" "Legacy system."
    (member "instructions" legacy |> to_string);
  check_bool "non-declared Responses omits prompt_cache_options" false
    (List.mem_assoc "prompt_cache_options" legacy_fields);
  check_int "non-declared Responses input has user only" 1
    (member "input" legacy |> to_list |> List.length)
;;

let test_responses_pre_system_context_explicit_breakpoint () =
  let expected_bp = `Assoc [ "mode", `String "explicit" ] in
  let sys_ctx text : message =
    { origin = Types.System_context
    ; role = User
    ; content = [ Text text ]
    ; name = None
    ; tool_call_id = None
    ; metadata = []
    }
  in
  let responses_json config messages =
    Responses.build_request ~config ~messages () |> Yojson.Safe.from_string
  in
  let gpt62_cfg =
    Provider_config.make
      ~kind:OpenAI_compat
      ~provider_id:"openai-responses"
      ~model_id:"gpt-6.2-sol"
      ~base_url:"https://api.openai.com"
      ~request_path:"/v1/responses"
      ~system_prompt:"Stable system instructions."
      ~cache_system_prompt:true
      ()
  in
  let rec count_breakpoints = function
    | `Assoc fields ->
      let self = if List.mem_assoc "prompt_cache_breakpoint" fields then 1 else 0 in
      List.fold_left (fun acc (_, v) -> acc + count_breakpoints v) self fields
    | `List items ->
      List.fold_left (fun acc v -> acc + count_breakpoints v) 0 items
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ -> 0
  in
  let check_explicit_mode label json =
    let pco = member "prompt_cache_options" json |> Yojson.Safe.Util.to_assoc in
    check_bool (label ^ " sets prompt_cache_options.mode=explicit") true
      (List.assoc_opt "mode" pco = Some (`String "explicit"));
    check_bool (label ^ " omits ttl on prompt_cache_options") false
      (List.mem_assoc "ttl" pco)
  in
  let check_no_explicit_mode label json =
    let fields = Yojson.Safe.Util.to_assoc json in
    check_bool (label ^ " omits prompt_cache_options") false
      (List.mem_assoc "prompt_cache_options" fields);
    check_int (label ^ " has 0 breakpoints") 0 (count_breakpoints json)
  in
  (* 1. Trailing System_context after User message marks the User input_text part. *)
  let after_user =
    responses_json gpt62_cfg [ msg User [ Text "turn input" ]; sys_ctx "ephemeral world state" ]
  in
  check_explicit_mode "after user" after_user;
  check_int "after user has exactly 1 breakpoint" 1 (count_breakpoints after_user);
  (match member "input" after_user |> to_list with
   | [ dev; usr; ext ] ->
     check_int "developer unmarked" 0 (count_breakpoints dev);
     check_int "trailing ext unmarked" 0 (count_breakpoints ext);
     (match member "content" usr |> to_list with
      | [ part ] ->
        check_bool "user input_text marked with explicit breakpoint" true
          (List.assoc_opt "prompt_cache_breakpoint" (Yojson.Safe.Util.to_assoc part)
           = Some expected_bp)
      | _ -> Alcotest.fail "expected single user content part")
   | _ -> Alcotest.fail "expected [developer; user; ext]");
  (* 2. Trailing System_context after string function_call_output converts output to [input_text]. *)
  let after_tool_str =
    responses_json
      gpt62_cfg
      [ msg User [ Text "run tool" ]
      ; msg Assistant [ ToolUse { id = "call_1"; name = "read"; input = `Assoc [] } ]
      ; msg
          Tool
          [ ToolResult
              { tool_use_id = "call_1"
              ; content = "tool text"
              ; outcome = Tool_succeeded
              ; json = None
              ; content_blocks = None
              }
          ]
      ; sys_ctx "ephemeral ext"
      ]
  in
  check_explicit_mode "after string tool result" after_tool_str;
  check_int "after string tool result has 1 breakpoint" 1 (count_breakpoints after_tool_str);
  (match member "input" after_tool_str |> to_list with
   | [ _dev; _usr; _call; tool_out; ext ] ->
     check_int "tool_out marked" 1 (count_breakpoints tool_out);
     check_int "ext unmarked" 0 (count_breakpoints ext);
     (match member "output" tool_out |> to_list with
      | [ part ] ->
        let pf = Yojson.Safe.Util.to_assoc part in
        check_bool "output converted to input_text" true
          (List.assoc_opt "type" pf = Some (`String "input_text"));
        check_bool "output text preserved" true
          (List.assoc_opt "text" pf = Some (`String "tool text"));
        check_bool "output carries explicit breakpoint" true
          (List.assoc_opt "prompt_cache_breakpoint" pf = Some expected_bp)
      | _ -> Alcotest.fail "expected single input_text part in function_call_output.output")
   | _ -> Alcotest.fail "expected 5 items for string tool result");
  (* 3. Trailing System_context after array function_call_output (with image) marks last eligible part. *)
  let img_block =
    Image
      { media_type = "image/png"
      ; source = Url "https://example.invalid/chart.png"
      }
  in
  let after_tool_arr =
    responses_json
      gpt62_cfg
      [ msg User [ Text "inspect" ]
      ; msg Assistant [ ToolUse { id = "call_2"; name = "view"; input = `Assoc [] } ]
      ; msg
          Tool
          [ ToolResult
              { tool_use_id = "call_2"
              ; content = ""
              ; outcome = Tool_succeeded
              ; json = None
              ; content_blocks = Some [ Text "caption"; img_block ]
              }
          ]
      ; sys_ctx "ephemeral ext"
      ]
  in
  check_explicit_mode "after array tool result" after_tool_arr;
  check_int "after array tool result has 1 breakpoint" 1 (count_breakpoints after_tool_arr);
  (match member "input" after_tool_arr |> to_list with
   | [ _dev; _usr; _call; tool_out; _ext ] ->
     (match member "output" tool_out |> to_list with
      | [ p1; p2 ] ->
        check_int "first tool output part unmarked" 0 (count_breakpoints p1);
        check_bool "last tool output image part marked" true
          (List.assoc_opt "prompt_cache_breakpoint" (Yojson.Safe.Util.to_assoc p2)
           = Some expected_bp)
      | _ -> Alcotest.fail "expected 2 parts in image tool output")
   | _ -> Alcotest.fail "expected 5 items for array tool result");
  (* 4. P0 output_text exclusion: Assistant before System_context walks backward to User (NEVER marks assistant output_text!). *)
  let after_assistant =
    responses_json
      gpt62_cfg
      [ msg User [ Text "earlier user" ]
      ; msg Assistant [ Text "assistant reply" ]
      ; sys_ctx "ephemeral ext"
      ]
  in
  check_explicit_mode "after assistant" after_assistant;
  check_int "after assistant has 1 breakpoint" 1 (count_breakpoints after_assistant);
  (match member "input" after_assistant |> to_list with
   | [ _dev; usr; asst; ext ] ->
     check_int "assistant output_text NEVER marked" 0 (count_breakpoints asst);
     check_int "preceding user marked" 1 (count_breakpoints usr);
     check_int "ext unmarked" 0 (count_breakpoints ext)
   | _ -> Alcotest.fail "expected [developer; user; assistant; ext]");
  (* 5. Developer-only prefix (System_context with no prior conversation) marks developer item. *)
  let dev_only = responses_json gpt62_cfg [ sys_ctx "ephemeral ext" ] in
  check_explicit_mode "developer-only prefix" dev_only;
  check_int "developer-only prefix has 1 breakpoint" 1 (count_breakpoints dev_only);
  (match member "input" dev_only |> to_list with
   | [ dev; ext ] ->
     check_int "developer marked" 1 (count_breakpoints dev);
     check_int "ext unmarked" 0 (count_breakpoints ext)
   | _ -> Alcotest.fail "expected [developer; ext]");
  (* 6. No eligible prefix item (no system_prompt, assistant only before ext) -> stays implicit (NEVER 0-bp explicit!). *)
  let no_eligible =
    responses_json
      { gpt62_cfg with system_prompt = None }
      [ msg Assistant [ Text "assistant only" ]; sys_ctx "ephemeral ext" ]
  in
  check_no_explicit_mode "no eligible prefix item stays implicit" no_eligible;
  (* 7. Mid-history System_context (not strictly trailing) -> stays implicit. *)
  let mid_history =
    responses_json
      gpt62_cfg
      [ sys_ctx "earlier ext"; msg User [ Text "user" ]; sys_ctx "trailing ext" ]
  in
  check_no_explicit_mode "mid-history System_context stays implicit" mid_history;
  (* 8. previous_response_id = Some _ -> stays implicit and keeps instructions. *)
  let with_prev =
    responses_json
      { gpt62_cfg with previous_response_id = Some "resp_prev_99" }
      [ msg User [ Text "follow up" ]; sys_ctx "ephemeral ext" ]
  in
  check_no_explicit_mode "previous_response_id stays implicit" with_prev;
  check_string "previous_response_id keeps instructions" "Stable system instructions."
    (member "instructions" with_prev |> to_string);
  (* 9. Pre-5.6 model (supports_explicit_cache_opt_out = false) -> untouched implicit mode. *)
  let legacy_cfg =
    Provider_config.make
      ~kind:OpenAI_compat
      ~provider_id:"openai"
      ~model_id:"gpt-5.5"
      ~base_url:"https://api.openai.com"
      ~request_path:"/v1/responses"
      ~system_prompt:"Legacy system."
      ~cache_system_prompt:true
      ()
  in
  check_no_explicit_mode
    "pre-5.6 model stays implicit"
    (responses_json legacy_cfg [ msg User [ Text "hi" ]; sys_ctx "ext" ]);
  (* 10. cache_system_prompt = false (1-shot opt-out) still emits explicit mode with 0 breakpoints. *)
  let opt_out =
    responses_json
      { gpt62_cfg with cache_system_prompt = false }
      [ msg User [ Text "one-shot" ]; sys_ctx "ext" ]
  in
  check_explicit_mode "1-shot opt-out keeps explicit mode" opt_out;
  check_int "1-shot opt-out keeps 0 breakpoints" 0 (count_breakpoints opt_out)
;;

let test_openrouter_top_level_cache_control_and_1h_pricing () =
  let messages = [ msg User [ Text "hello" ] ] in
  let chat_json config =
    Backend_openai_request.build_request ~config ~messages () |> Yojson.Safe.from_string
  in
  let or_claude_cfg =
    Provider_config.make
      ~kind:OpenAI_compat
      ~provider_id:"openrouter"
      ~model_id:"anthropic/claude-opus-5"
      ~base_url:"https://openrouter.ai/api/v1"
      ~cache_system_prompt:true
      ()
  in
  (* 5m default emits top-level {"type":"ephemeral"} with no "ttl". *)
  let body_5m = chat_json or_claude_cfg in
  let cc_5m = member "cache_control" body_5m in
  check_string "5m cache_control.type" "ephemeral" (member "type" cc_5m |> to_string);
  check_bool "5m cache_control omits ttl" false
    (List.mem_assoc "ttl" (Yojson.Safe.Util.to_assoc cc_5m));
  (* 1h extended TTL emits top-level {"type":"ephemeral","ttl":"1h"}. *)
  let or_claude_1h = { or_claude_cfg with cache_extended_ttl = true } in
  let body_1h = chat_json or_claude_1h in
  let cc_1h = member "cache_control" body_1h in
  check_string "1h cache_control.type" "ephemeral" (member "type" cc_1h |> to_string);
  check_string "1h cache_control.ttl" "1h" (member "ttl" cc_1h |> to_string);
  (* Pricing uses cache_write_multiplier (1.25x) for 5m and cache_write_1h_multiplier (2.0x) for 1h. *)
  let write_usage : Types.api_usage =
    { input_tokens = 1_000_000
    ; output_tokens = 0
    ; cache_creation_input_tokens = 1_000_000
    ; cache_read_input_tokens = 0
    ; cost_usd = None
    }
  in
  let priced_5m =
    Pricing.annotate_usage_cost
      ~source:(Provider_config.pricing_source or_claude_cfg)
      ~model_id:"anthropic/claude-opus-5"
      write_usage
  in
  let priced_1h =
    Pricing.annotate_usage_cost
      ~source:(Provider_config.pricing_source or_claude_1h)
      ~model_id:"anthropic/claude-opus-5"
      write_usage
  in
  Alcotest.(check (option (float 0.0001)))
    "5m OpenRouter Claude cache write uses 1.25x ($6.25/1M)"
    (Some 6.25)
    priced_5m.cost_usd;
  Alcotest.(check (option (float 0.0001)))
    "1h OpenRouter Claude cache write uses 2.0x ($10.0/1M)"
    (Some 10.0)
    priced_1h.cost_usd;
  (* cache_system_prompt = false omits cache_control even when cache_extended_ttl = true. *)
  let body_off =
    chat_json { or_claude_1h with cache_system_prompt = false }
    |> Yojson.Safe.Util.to_assoc
  in
  check_bool "cache_system_prompt=false omits cache_control" false
    (List.mem_assoc "cache_control" body_off);
  (* Non-Anthropic OpenRouter models and non-OpenRouter providers omit cache_control. *)
  List.iter
    (fun (label, kind, provider_id, model_id, base_url) ->
       let cfg =
         Provider_config.make
           ~kind
           ?provider_id
           ~model_id
           ~base_url
           ~cache_system_prompt:true
           ~cache_extended_ttl:true
           ()
       in
       let fields = chat_json cfg |> Yojson.Safe.Util.to_assoc in
       check_bool (label ^ " omits cache_control") false
         (List.mem_assoc "cache_control" fields))
    [ "openrouter gpt", Provider_config.OpenAI_compat, Some "openrouter", "openai/gpt-5.6-sol", "https://openrouter.ai/api/v1"
    ; "openrouter deepseek 1214", Provider_config.OpenAI_compat, Some "openrouter", "deepseek/deepseek-v4.1-flash-1214", "https://openrouter.ai/api/v1"
    ; "openrouter deepseek", Provider_config.OpenAI_compat, Some "openrouter", "deepseek/deepseek-v4.1-flash-1017", "https://openrouter.ai/api/v1"
    ; "openrouter gemini", Provider_config.OpenAI_compat, Some "openrouter", "google/gemini-3.8-flash", "https://openrouter.ai/api/v1"
    ; "direct openai", Provider_config.OpenAI_compat, Some "openai", "gpt-5.5", "https://api.openai.com/v1"
    ; "direct mistral", Provider_config.OpenAI_compat, Some "mistral", "mistral-large-4", "https://api.mistral.ai/v1"
    ; "anonymous compat", Provider_config.OpenAI_compat, None, "anthropic/claude-opus-5", "https://example.invalid/v1"
    ]
;;

let test_openrouter_provider_routing_filter_serialization () =
  let messages = [ msg User [ Text "hello" ] ] in
  let chat_json config =
    Backend_openai_request.build_request ~config ~messages () |> Yojson.Safe.from_string
  in
  let or_base =
    Provider_config.make
      ~kind:OpenAI_compat
      ~provider_id:"openrouter"
      ~model_id:"qwen/qwen3.8-max-0902"
      ~base_url:"https://openrouter.ai/api/v1"
      ()
  in
  (* Empty lists omit "provider" entirely (never emit {} or []). *)
  let base_fields = chat_json or_base |> Yojson.Safe.Util.to_assoc in
  check_bool "empty provider filters omit provider field" false
    (List.mem_assoc "provider" base_fields);
  (* provider_only emits {"only": [...]} without "ignore", "order", or "sort". *)
  let only_body = chat_json { or_base with provider_only = [ "alibaba/us-east-1" ] } in
  let only_obj = member "provider" only_body |> Yojson.Safe.Util.to_assoc in
  check_bool "only present" true
    (List.assoc_opt "only" only_obj = Some (`List [ `String "alibaba/us-east-1" ]));
  List.iter
    (fun k -> check_bool ("only omits " ^ k) false (List.mem_assoc k only_obj))
    [ "ignore"; "order"; "sort" ];
  (* provider_ignore emits {"ignore": [...]} without "only". *)
  let ignore_body = chat_json { or_base with provider_ignore = [ "amazon-bedrock" ] } in
  let ignore_obj = member "provider" ignore_body |> Yojson.Safe.Util.to_assoc in
  check_bool "ignore present" true
    (List.assoc_opt "ignore" ignore_obj = Some (`List [ `String "amazon-bedrock" ]));
  check_bool "ignore omits only" false (List.mem_assoc "only" ignore_obj);
  (* Disjoint only + ignore emits both under "provider". *)
  let both_body =
    chat_json
      { or_base with
        provider_only = [ "alibaba/us-east-1"; "deepinfra" ]
      ; provider_ignore = [ "amazon-bedrock" ]
      }
  in
  let both_obj = member "provider" both_body |> Yojson.Safe.Util.to_assoc in
  check_bool "both carries only" true
    (List.assoc_opt "only" both_obj
     = Some (`List [ `String "alibaba/us-east-1"; `String "deepinfra" ]));
  check_bool "both carries ignore" true
    (List.assoc_opt "ignore" both_obj = Some (`List [ `String "amazon-bedrock" ]));
  (* Providers with supports_provider_routing_filter = false never emit "provider". *)
  List.iter
    (fun (label, kind, provider_id, model_id, base_url) ->
       let cfg =
         Provider_config.make
           ~kind
           ?provider_id
           ~model_id
           ~base_url
           ~provider_only:[ "alibaba/us-east-1" ]
           ~provider_ignore:[ "amazon-bedrock" ]
           ()
       in
       let fields = chat_json cfg |> Yojson.Safe.Util.to_assoc in
       check_bool (label ^ " omits provider filter") false (List.mem_assoc "provider" fields))
    [ "direct openai", Provider_config.OpenAI_compat, Some "openai", "gpt-5.5", "https://api.openai.com/v1"
    ; "direct mistral", Provider_config.OpenAI_compat, Some "mistral", "mistral-large-4", "https://api.mistral.ai/v1"
    ; "anonymous compat", Provider_config.OpenAI_compat, None, "qwen/qwen3.8-max-0902", "https://example.invalid/v1"
    ]
;;

let test_openrouter_pre_ext_breakpoints_and_gpt_explicit_opt_out () =
  let sys_ctx text =
    { (msg User [ Text text ]) with Types.origin = Types.System_context }
  in
  let chat_json ~config ~messages =
    Backend_openai_request.build_request ~config ~messages () |> Yojson.Safe.from_string
  in
  let msg_part_field field msg_json =
    match member "content" msg_json with
    | `List parts ->
      List.find_map
        (function
          | `Assoc kv -> List.assoc_opt field kv
          | _ -> None)
        parts
    | _ -> None
  in
  let or_claude =
    Provider_config.make
      ~kind:OpenAI_compat
      ~provider_id:"openrouter"
      ~model_id:"anthropic/claude-opus-5"
      ~base_url:"https://openrouter.ai/api/v1"
      ~cache_system_prompt:true
      ()
  in
  (* Part A.1: Claude pre-ext on user message (5m) omits top-level cache_control. *)
  let claude_user =
    chat_json ~config:or_claude ~messages:[ msg User [ Text "hi" ]; sys_ctx "ephemeral" ]
  in
  check_bool "Claude pre-ext omits top-level cache_control" false
    (List.mem_assoc "cache_control" (Yojson.Safe.Util.to_assoc claude_user));
  let cu_msgs = member "messages" claude_user |> to_list in
  check_int "Claude pre-ext preserves message count" 2 (List.length cu_msgs);
  check_bool "Claude pre-ext marks user text part" true
    (msg_part_field "cache_control" (List.nth cu_msgs 0)
     = Some (`Assoc [ "type", `String "ephemeral" ]));
  check_bool "Claude trailing ext carries no cache_control" true
    (msg_part_field "cache_control" (List.nth cu_msgs 1) = None);
  (* Part A.2: Claude 1h TTL on pre-ext block breakpoint. *)
  let claude_1h =
    chat_json
      ~config:{ or_claude with cache_extended_ttl = true }
      ~messages:[ msg User [ Text "hi" ]; sys_ctx "ephemeral" ]
  in
  check_bool "Claude 1h pre-ext omits top-level cache_control" false
    (List.mem_assoc "cache_control" (Yojson.Safe.Util.to_assoc claude_1h));
  check_bool "Claude 1h pre-ext sets ttl=1h on block" true
    (msg_part_field "cache_control" (List.nth (member "messages" claude_1h |> to_list) 0)
     = Some (`Assoc [ "type", `String "ephemeral"; "ttl", `String "1h" ]));
  (* Part A.3: Claude pre-ext on tool role message. *)
  let tool_msgs =
    [ msg User [ Text "check" ]
    ; msg Assistant [ ToolUse { id = "call_1"; name = "ls"; input = `Assoc [] } ]
    ; msg Tool
        [ ToolResult
            { tool_use_id = "call_1"
            ; content = "file_a.ml"
            ; outcome = Tool_succeeded
            ; json = None
            ; content_blocks = None
            }
        ]
    ; sys_ctx "ephemeral"
    ]
  in
  let claude_tool = chat_json ~config:or_claude ~messages:tool_msgs in
  let ct_msgs = member "messages" claude_tool |> to_list in
  check_bool "Claude tool pre-ext omits top-level cache_control" false
    (List.mem_assoc "cache_control" (Yojson.Safe.Util.to_assoc claude_tool));
  check_string "tool message stays role=tool" "tool"
    (List.nth ct_msgs 2 |> member "role" |> to_string);
  check_bool "Claude tool pre-ext marks tool message" true
    (msg_part_field "cache_control" (List.nth ct_msgs 2)
     = Some (`Assoc [ "type", `String "ephemeral" ]));
  (* Part A.4: Claude pre-ext on non-blank assistant message. *)
  let claude_asst =
    chat_json
      ~config:or_claude
      ~messages:[ msg User [ Text "q" ]; msg Assistant [ Text "reply" ]; sys_ctx "ext" ]
  in
  let ca_msgs = member "messages" claude_asst |> to_list in
  check_bool "Claude marks non-blank assistant" true
    (msg_part_field "cache_control" (List.nth ca_msgs 1)
     = Some (`Assoc [ "type", `String "ephemeral" ]));
  (* Part A.5: Claude walks backward past content:null assistant, blank assistant,
     and image-only user to mark earlier non-blank user text. *)
  let claude_skip =
    chat_json
      ~config:or_claude
      ~messages:
        [ msg User [ Text "stable user" ]
        ; msg Assistant [ ToolUse { id = "call_2"; name = "noop"; input = `Assoc [] } ]
        ; msg Assistant [ Text "   " ]
        ; msg User [ Image { media_type = "image/png"; source = Types.Base64 "png" } ]
        ; sys_ctx "ext"
        ]
  in
  let cs_msgs = member "messages" claude_skip |> to_list in
  check_bool "Claude skip omits top-level cache_control" false
    (List.mem_assoc "cache_control" (Yojson.Safe.Util.to_assoc claude_skip));
  check_bool "Claude skip marks stable user message" true
    (msg_part_field "cache_control" (List.nth cs_msgs 0)
     = Some (`Assoc [ "type", `String "ephemeral" ]));
  (* Part A.6: Claude system-only prefix before trailing System_context. *)
  let claude_sys_only =
    chat_json
      ~config:{ or_claude with system_prompt = Some "System rules." }
      ~messages:[ sys_ctx "ext" ]
  in
  let cso_msgs = member "messages" claude_sys_only |> to_list in
  check_bool "Claude system-only pre-ext omits top-level cache_control" false
    (List.mem_assoc "cache_control" (Yojson.Safe.Util.to_assoc claude_sys_only));
  check_string "first message is system" "system"
    (List.nth cso_msgs 0 |> member "role" |> to_string);
  check_bool "Claude system-only marks system message" true
    (msg_part_field "cache_control" (List.nth cso_msgs 0)
     = Some (`Assoc [ "type", `String "ephemeral" ]));
  (* Part A.7: Claude mid-history System_context falls back to top-level cache_control. *)
  let claude_mid =
    chat_json
      ~config:or_claude
      ~messages:
        [ msg User [ Text "u1" ]
        ; sys_ctx "mid"
        ; msg User [ Text "u2" ]
        ; sys_ctx "tail"
        ]
  in
  check_bool "Claude mid-history falls back to top-level cache_control" true
    (member "cache_control" claude_mid = `Assoc [ "type", `String "ephemeral" ]);
  List.iter
    (fun m ->
       check_bool "Claude mid-history adds no block cache_control" true
         (msg_part_field "cache_control" m = None))
    (member "messages" claude_mid |> to_list);
  (* Part A.8: Claude empty prefix before ext falls back to top-level cache_control. *)
  let claude_empty_prefix = chat_json ~config:or_claude ~messages:[ sys_ctx "only ext" ] in
  check_bool "Claude empty prefix falls back to top-level cache_control" true
    (member "cache_control" claude_empty_prefix = `Assoc [ "type", `String "ephemeral" ]);
  (* Part B: OpenRouter GPT-5.6 / GPT-6 rows. *)
  let or_gpt =
    Provider_config.make
      ~kind:OpenAI_compat
      ~provider_id:"openrouter"
      ~model_id:"openai/gpt-5.6-sol"
      ~base_url:"https://openrouter.ai/api/v1"
      ~cache_system_prompt:true
      ()
  in
  let explicit_mode = `Assoc [ "mode", `String "explicit" ] in
  (* Part B.1: 1-shot opt-out (cache_system_prompt = false) emits 0-bp explicit mode. *)
  let gpt_opt_out =
    chat_json
      ~config:{ or_gpt with cache_system_prompt = false }
      ~messages:[ msg User [ Text "one-shot" ] ]
  in
  check_bool "OpenRouter GPT 1-shot opt-out emits prompt_cache_options explicit" true
    (member "prompt_cache_options" gpt_opt_out = explicit_mode);
  check_bool "OpenRouter GPT 1-shot opt-out omits cache_control" false
    (List.mem_assoc "cache_control" (Yojson.Safe.Util.to_assoc gpt_opt_out));
  (* Part B.2: Multi-turn pre-ext skips assistant to avoid ResponseOutputText 400. *)
  let gpt_skip_asst =
    chat_json
      ~config:or_gpt
      ~messages:[ msg User [ Text "q1" ]; msg Assistant [ Text "answer" ]; sys_ctx "ext" ]
  in
  let ga_msgs = member "messages" gpt_skip_asst |> to_list in
  check_bool "OpenRouter GPT pre-ext emits prompt_cache_options explicit" true
    (member "prompt_cache_options" gpt_skip_asst = explicit_mode);
  check_bool "OpenRouter GPT pre-ext skips assistant" true
    (msg_part_field "prompt_cache_breakpoint" (List.nth ga_msgs 1) = None);
  check_bool "OpenRouter GPT pre-ext marks preceding user" true
    (msg_part_field "prompt_cache_breakpoint" (List.nth ga_msgs 0) = Some explicit_mode);
  check_bool "OpenRouter GPT trailing ext has no breakpoint" true
    (msg_part_field "prompt_cache_breakpoint" (List.nth ga_msgs 2) = None);
  (* Part B.3: Multi-turn pre-ext on tool role message. *)
  let gpt_tool = chat_json ~config:or_gpt ~messages:tool_msgs in
  let gt_msgs = member "messages" gpt_tool |> to_list in
  check_bool "OpenRouter GPT tool pre-ext emits prompt_cache_options explicit" true
    (member "prompt_cache_options" gpt_tool = explicit_mode);
  check_bool "OpenRouter GPT tool pre-ext marks tool message" true
    (msg_part_field "prompt_cache_breakpoint" (List.nth gt_msgs 2) = Some explicit_mode);
  (* Part B.4: Assistant-only prefix with caching enabled stays implicit (never 0-bp explicit). *)
  let gpt_asst_only =
    chat_json
      ~config:or_gpt
      ~messages:[ msg Assistant [ Text "only assistant" ]; sys_ctx "ext" ]
  in
  check_bool "OpenRouter GPT assistant-only prefix omits prompt_cache_options" false
    (List.mem_assoc "prompt_cache_options" (Yojson.Safe.Util.to_assoc gpt_asst_only));
  (* Part B.5: Mid-history System_context stays implicit. *)
  let gpt_mid =
    chat_json
      ~config:or_gpt
      ~messages:
        [ msg User [ Text "u1" ]
        ; sys_ctx "mid"
        ; msg User [ Text "u2" ]
        ; sys_ctx "tail"
        ]
  in
  check_bool "OpenRouter GPT mid-history stays implicit" false
    (List.mem_assoc "prompt_cache_options" (Yojson.Safe.Util.to_assoc gpt_mid));
  (* Negative isolation: implicit-only OpenRouter rows and non-OpenRouter providers
     never emit cache_control, prompt_cache_options, or prompt_cache_breakpoint. *)
  List.iter
    (fun (label, provider_id, model_id, base_url) ->
       List.iter
         (fun cache_system_prompt ->
            let cfg =
              Provider_config.make
                ~kind:OpenAI_compat
                ?provider_id
                ~model_id
                ~base_url
                ~cache_system_prompt
                ()
            in
            let body =
              chat_json ~config:cfg ~messages:[ msg User [ Text "q" ]; sys_ctx "ext" ]
            in
            let fields = Yojson.Safe.Util.to_assoc body in
            check_bool (label ^ " omits cache_control") false
              (List.mem_assoc "cache_control" fields);
            check_bool (label ^ " omits prompt_cache_options") false
              (List.mem_assoc "prompt_cache_options" fields);
            List.iter
              (fun m ->
                 check_bool (label ^ " omits block cache_control") true
                   (msg_part_field "cache_control" m = None);
                 check_bool (label ^ " omits block prompt_cache_breakpoint") true
                   (msg_part_field "prompt_cache_breakpoint" m = None))
              (member "messages" body |> to_list))
         [ true; false ])
    [ "openrouter deepseek 1214", Some "openrouter", "deepseek/deepseek-v4.1-flash-1214", "https://openrouter.ai/api/v1"
    ; "openrouter deepseek", Some "openrouter", "deepseek/deepseek-v4.1-flash-1017", "https://openrouter.ai/api/v1"
    ; "openrouter gemini", Some "openrouter", "google/gemini-3.8-flash", "https://openrouter.ai/api/v1"
    ; "direct openai gpt-5.5", Some "openai", "gpt-5.5", "https://api.openai.com/v1"
    ; "anonymous compat", None, "openai/gpt-5.6-sol", "https://example.invalid/v1"
    ]
;;

let test_llama_server_timings_cache_n_and_openrouter_byok_cost () =
  (* 1. llama-server sync: timings.cache_n backfills cache_read_input_tokens
     when prompt_cache_hit_tokens and prompt_tokens_details.cached_tokens are absent. *)
  let llama_sync =
    Yojson.Safe.from_string
      {|{
        "id": "chat-llama-1",
        "model": "qwen3.8-27b",
        "choices": [{"index": 0, "finish_reason": "stop", "message": {"role": "assistant", "content": "ok"}}],
        "usage": {"prompt_tokens": 2000, "completion_tokens": 12},
        "timings": {"cache_n": 1741, "prompt_n": 259, "predicted_n": 12}
      }|}
  in
  (match Parse.parse_openai_response_result_json llama_sync with
   | Ok resp ->
     (match resp.usage with
      | Some u ->
        check_int "llama sync input_tokens" 2000 u.input_tokens;
        check_int "llama sync cache_read backfilled from timings.cache_n" 1741
          u.cache_read_input_tokens
      | None -> Alcotest.fail "expected usage");
     Alcotest.(check (option int)) "llama sync reported_cache_read" (Some 1741)
       (Types.reported_cache_read_input_tokens resp)
   | Error _ -> Alcotest.fail "expected Ok llama sync response");
  (* Explicit cached_tokens = 0 takes precedence over timings.cache_n. *)
  let explicit_zero =
    Yojson.Safe.from_string
      {|{
        "usage": {"prompt_tokens": 2000, "completion_tokens": 12, "prompt_tokens_details": {"cached_tokens": 0}},
        "timings": {"cache_n": 1741}
      }|}
  in
  (match Parse.delta_usage_of_openai_json explicit_zero with
   | Some u ->
     Alcotest.(check (option int)) "explicit cached_tokens=0 wins over timings.cache_n"
       (Some 0) u.cache_read_input_tokens
   | None -> Alcotest.fail "expected delta_usage");
  (* Out-of-bounds (> prompt_tokens) and negative timings.cache_n are rejected. *)
  List.iter
    (fun (label, cache_n) ->
       let raw =
         Yojson.Safe.from_string
           (Printf.sprintf
              {|{"usage": {"prompt_tokens": 100, "completion_tokens": 5}, "timings": {"cache_n": %d}}|}
              cache_n)
       in
       match Parse.delta_usage_of_openai_json raw with
       | Some u ->
         Alcotest.(check (option int)) (label ^ " rejected") None u.cache_read_input_tokens
       | None -> Alcotest.fail "expected delta_usage")
    [ "cache_n > prompt_tokens", 101; "negative cache_n", -1 ];
  (* Absent prompt_tokens must not admit unbounded timings.cache_n. *)
  (match
     Parse.delta_usage_of_openai_json
       (Yojson.Safe.from_string
          {|{"usage": {"completion_tokens": 5}, "timings": {"cache_n": 10}}|})
   with
   | Some u ->
     Alcotest.(check (option int)) "cache_n without prompt_tokens rejected"
       None u.cache_read_input_tokens
   | None -> Alcotest.fail "expected delta_usage");
  (* 2. OpenRouter BYOK cost_details.upstream_inference_cost semantics. *)
  let check_cost label expected json_str =
    let raw = Yojson.Safe.from_string json_str in
    match Parse.delta_usage_of_openai_json raw with
    | Some u ->
      Alcotest.(check (option (float 0.000001))) label expected u.cost_usd
    | None -> Alcotest.fail ("expected delta_usage for " ^ label)
  in
  check_cost "BYOK adds OpenRouter fee + upstream_inference_cost" (Some 0.042)
    {|{"usage": {"prompt_tokens": 100, "completion_tokens": 10, "is_byok": true, "cost": 0.002, "cost_details": {"upstream_inference_cost": 0.04}}}|};
  check_cost "BYOK with 0.0 fee reports upstream_inference_cost" (Some 0.04)
    {|{"usage": {"prompt_tokens": 100, "completion_tokens": 10, "is_byok": true, "cost": 0.0, "cost_details": {"upstream_inference_cost": 0.04}}}|};
  check_cost "BYOK with null cost falls back to upstream_inference_cost" (Some 0.04)
    {|{"usage": {"prompt_tokens": 100, "completion_tokens": 10, "is_byok": true, "cost": null, "cost_details": {"upstream_inference_cost": 0.04}}}|};
  check_cost "BYOK with null/negative upstream keeps direct cost" (Some 0.002)
    {|{"usage": {"prompt_tokens": 100, "completion_tokens": 10, "is_byok": true, "cost": 0.002, "cost_details": {"upstream_inference_cost": -1.0}}}|};
  check_cost "non-BYOK (is_byok=false) keeps usage.cost untouched" (Some 0.05)
    {|{"usage": {"prompt_tokens": 100, "completion_tokens": 10, "is_byok": false, "cost": 0.05, "cost_details": {"upstream_inference_cost": 0.04}}}|};
  check_cost "absent is_byok keeps usage.cost untouched" (Some 0.05)
    {|{"usage": {"prompt_tokens": 100, "completion_tokens": 10, "cost": 0.05, "cost_details": {"upstream_inference_cost": 0.04}}}|}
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

let test_tool_image_followups_preserve_batch_order () =
  let open Yojson.Safe.Util in
  let png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+a14sAAAAASUVORK5CYII=" in
  let image = image_block ~media_type:"image/png" ~source:(Base64 png) in
  let result id blocks =
    ToolResult { tool_use_id = id; content = "read " ^ id; outcome = Tool_succeeded
               ; json = None; content_blocks = blocks }
  in
  let messages =
    [ msg User [ Text "Inspect both artifacts" ]
    ; msg Assistant [ ToolUse { id="a"; name="Read"; input=`Assoc [] }
                    ; ToolUse { id="b"; name="Read"; input=`Assoc [] } ]
    ; msg Tool [ result "a" (Some [ Text "first image"; image ]) ]
    ; msg Tool [ result "b" None ] ]
  in
  let dialect = Reasoning_dialect.of_capabilities Capabilities.default_capabilities in
  let wire = dialect_messages_of_history dialect messages in
  check_bool "all tool replies precede image user followup" true
    (List.map (fun item -> item |> member "role" |> to_string) wire
     = [ "user"; "assistant"; "tool"; "tool"; "user" ]);
  let followup = List.nth wire 4 |> member "content" |> to_list in
  check_bool "OpenAI gets image_url bytes" true
    (List.exists (fun item ->
       match item |> member "image_url" with
       | `Assoc fields ->
         List.assoc_opt "url" fields = Some (`String ("data:image/png;base64," ^ png))
       | `Null -> false
       | _ -> Alcotest.fail "image_url must be an object") followup);
  check_string "original result summary" "read a"
    (List.nth wire 2 |> member "content" |> to_string);
  let ollama = ollama_messages ~supports_image_input:true messages in
  check_bool "Ollama tool images introduce no caller-query boundary" true
    (List.map (fun item -> item |> member "role" |> to_string) ollama
     = [ "user"; "assistant"; "tool"; "tool" ]);
  check_bool "Ollama keeps image on the owning result" true
    (List.nth ollama 2 |> member "images" = `List [ `String png ]);
  check_string "Ollama image retains resolved tool name" "Read"
    (List.nth ollama 2 |> member "tool_name" |> to_string);
  check_bool "Ollama retains structured text without duplicating image bytes" true
    (List.nth ollama 2 |> member "content" |> to_string |> Yojson.Safe.from_string
     = `List [ Api_common.content_block_to_json (Text "first image") ]);
  check_bool "Ollama does not attach an image to the next result" true
    (List.nth ollama 3 |> member "images" = `Null);
  let caps = Capabilities.default_capabilities in
  check_bool "unsupported image capability still rejects" true
    (Result.is_error
       (Serialize.ollama_messages_of_history ~modality_priority:caps.modality_priority
          ~supports_image_input:false ~supports_document_input:false messages));
  let native_config supports_image_input =
    Provider_config.make ~kind:Ollama ~model_id:"tool-image-fixture"
      ~base_url:"http://127.0.0.1:11434" ~max_tokens:1024
      ~model_capabilities_override:{ caps with supports_image_input } ()
  in
  (match Backend_ollama.build_request ~config:(native_config false) ~messages () with
   | _ -> Alcotest.fail "production request accepted undeclared image capability"
   | exception Invalid_argument _ -> ());
  let native_request = Backend_ollama.build_request
      ~config:(native_config true) ~messages () |> Yojson.Safe.from_string in
  let native_messages = native_request |> member "messages" |> to_list in
  check_bool "production request carries image on tool without a synthetic user" true
    (List.map (fun item -> item |> member "role" |> to_string) native_messages
       = [ "user"; "assistant"; "tool"; "tool" ]
     && (List.nth native_messages 2 |> member "images" = `List [ `String png ]));
  let with_human = ollama_messages ~supports_image_input:true
      (messages @ [msg User [Text "Now inspect the next artifact"]]) in
  check_bool "a real later human still creates its own query boundary" true
    (List.map (fun item -> item |> member "role" |> to_string) with_human
     = [ "user"; "assistant"; "tool"; "tool"; "user" ]);
  let gemini, _ = Backend_gemini.contents_of_messages ~supports_function_response_parts:false messages in
  let parts = List.concat_map (fun item -> item |> member "parts" |> to_list) gemini in
  let rec check_after_results count = function
    | [] -> Alcotest.fail "Gemini image omitted"
    | part :: _ when part |> member "inlineData" <> `Null ->
      check_int "both function responses precede image" 2 count;
      check_string "Gemini gets inline image bytes" png
        (part |> member "inlineData" |> member "data" |> to_string)
    | part :: rest ->
      check_after_results
        (count + if part |> member "functionResponse" = `Null then 0 else 1) rest
  in
  check_after_results 0 parts;
  check_bool "canonical image-bearing history unchanged" true
    (match (List.nth messages 2).content with
     | [ ToolResult { content_blocks = Some [ Text "first image"; actual ]; _ } ] -> actual = image
     | _ -> false)
;;

let test_ollama_tool_media_occurrence_ownership () =
  let image data = image_block ~media_type:"image/png" ~source:(Base64 data) in
  let result id blocks =
    ToolResult { tool_use_id = id; content = "summary"; outcome = Tool_succeeded
               ; json = None; content_blocks = Some blocks }
  in
  let use name = msg Assistant [ ToolUse { id="reused"; name; input=`Assoc [] } ] in
  let first = result "reused" [image "first"; image "second"] in
  let nested = result "nested" [Text "nested text"; image "third"] in
  let history = [msg User [Text "Inspect"]; use "Read"; msg Tool [first]
               ; use "Screenshot"; msg Tool [result "reused" [nested]]] in
  let wire = ollama_messages ~supports_image_input:true history in
  check_bool "image-only response preserves its summary" true
    (List.nth wire 2 |> member "content" = `String "summary");
  check_bool "images retain source order inside one occurrence" true
    (List.nth wire 2 |> member "images" = `List [`String "first"; `String "second"]);
  check_bool "reused id owns only its current result images" true
    (List.nth wire 4 |> member "images" = `List [`String "third"]);
  check_string "later occurrence resolves its own name" "Screenshot"
    (List.nth wire 4 |> member "tool_name" |> to_string);
  let nested_wire = List.nth wire 4 |> member "content" |> to_string
      |> Yojson.Safe.from_string |> to_list |> List.hd in
  check_bool "nested result retains its text and identity without image duplication" true
    (nested_wire = Api_common.content_block_to_json (result "nested" [Text "nested text"]));
  let invalid_image = image_block ~media_type:"image/png"
      ~source:(Url "https://example.test/image.png") in
  let caps = Capabilities.default_capabilities in
  check_bool "native tool URL image returns typed Error" true
    (Result.is_error
       (Serialize.ollama_messages_of_history
          ~modality_priority:caps.modality_priority
          ~supports_image_input:true
          ~supports_document_input:false
          [msg User [Text "Inspect"]; use "Read"; msg Tool [result "reused" [invalid_image]]]));
  check_bool "orphaned tool media is still rejected" true
    (Result.is_error (Serialize.ollama_messages_of_history
      ~modality_priority:caps.modality_priority ~supports_image_input:true
      ~supports_document_input:false [msg Tool [first]]))
;;

let test_tool_image_degrades_without_declared_capability () =
  let open Yojson.Safe.Util in
  let substring_present haystack needle =
    let needle_length = String.length needle in
    let rec from index =
      if index + needle_length > String.length haystack then false
      else if String.sub haystack index needle_length = needle then true
      else from (index + 1)
    in
    from 0
  in
  let png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+a14sAAAAASUVORK5CYII=" in
  let image = image_block ~media_type:"image/png" ~source:(Base64 png) in
  let result blocks =
    ToolResult { tool_use_id = "a"; content = "read a"; outcome = Tool_succeeded
               ; json = None; content_blocks = blocks }
  in
  let messages =
    [ msg User [ Text "Inspect the artifact" ]
    ; msg Assistant [ ToolUse { id = "a"; name = "Read"; input = `Assoc [] } ]
    ; msg Tool [ result (Some [ Text "the image"; image ]) ] ]
  in
  let omission =
    "[image omitted: this model does not accept image input (media_type image/png)]"
  in
  let has_image_part item =
    match item |> member "content" with
    | `List parts ->
      List.exists (fun part -> part |> member "image_url" <> `Null) parts
    | _ -> false
  in
  let wire_roles body =
    List.map (fun item -> item |> member "role" |> to_string)
      (body |> member "messages" |> to_list)
  in
  (* The degrader itself: nested tool-result images are rewritten and
     counted; a capable model's history passes through untouched. *)
  let degraded_messages, degraded_count =
    Api_common.degrade_image_messages ~supports_image_input:false messages
  in
  check_int "one image degraded" 1 degraded_count;
  check_bool "placeholder replaces the nested image" true
    (match (List.nth degraded_messages 2).content with
     | [ ToolResult { content_blocks = Some [ Text _; Text text ]; _ } ] ->
       text = omission
     | _ -> false);
  let capable_messages, capable_count =
    Api_common.degrade_image_messages ~supports_image_input:true messages
  in
  check_int "capable model degrades nothing" 0 capable_count;
  check_bool "capable history is untouched" true (capable_messages = messages);
  (* OpenAI production boundary: the wire carries no image_url, names the
     omission, and projects no image followup turn. *)
  let text_only_caps =
    { Capabilities.openai_compat_chat_capabilities with
      supports_image_input = false }
  in
  let openai_config =
    Provider_config.make
      ~kind:OpenAI_compat ~model_id:"tool-image-text-only"
      ~base_url:"https://codec.test" ~request_path:"/v1/chat/completions"
      ~max_tokens:128
      ~model_capabilities_override:text_only_caps
      ()
  in
  let body =
    Backend_openai_request.build_request ~config:openai_config ~messages ()
    |> Yojson.Safe.from_string
  in
  check_bool "text-only wire carries no image_url" true
    (not
       (List.exists has_image_part
          (body |> member "messages" |> to_list)));
  check_bool "no image followup turn is projected" true
    (wire_roles body = [ "user"; "assistant"; "tool" ]);
  check_bool "omission is named on the OpenAI wire" true
    (substring_present (Yojson.Safe.to_string body) omission);
  (* Declared capability keeps the native projection on the same boundary. *)
  let image_caps = Capabilities.openai_compat_chat_capabilities in
  let openai_image_config =
    Provider_config.make
      ~kind:OpenAI_compat ~model_id:"tool-image-capable"
      ~base_url:"https://codec.test" ~request_path:"/v1/chat/completions"
      ~max_tokens:128
      ~model_capabilities_override:image_caps
      ()
  in
  let image_body =
    Backend_openai_request.build_request ~config:openai_image_config
      ~messages ()
    |> Yojson.Safe.from_string
  in
  check_bool "capable wire still carries image_url" true
    (List.exists has_image_part
       (image_body |> member "messages" |> to_list));
  check_bool "capable wire projects the followup turn" true
    (wire_roles image_body = [ "user"; "assistant"; "tool"; "user" ]);
  (* Gemini production boundary: same gate, inlineData instead of
     image_url. *)
  let gemini_config =
    Provider_config.make
      ~kind:Gemini ~model_id:"tool-image-text-only-gemini"
      ~base_url:"https://generativelanguage.googleapis.com/v1beta"
      ~max_tokens:128
      ~model_capabilities_override:
        { Capabilities.gemini_capabilities with supports_image_input = false }
      ()
  in
  let gemini_body =
    Backend_gemini.build_request ~config:gemini_config ~messages ()
  in
  check_bool "Gemini text-only wire carries no inlineData" true
    (not (substring_present gemini_body "inlineData"));
  check_bool "omission is named on the Gemini wire" true
    (substring_present gemini_body omission);
  check_bool "canonical image-bearing history unchanged" true
    (match (List.nth messages 2).content with
     | [ ToolResult { content_blocks = Some [ _; Image _ ]; _ } ] -> true
     | _ -> false)
;;

let test_tool_document_audio_degrade_without_declared_capability () =
  let open Yojson.Safe.Util in
  let substring_present haystack needle =
    let needle_length = String.length needle in
    let rec from index =
      if index + needle_length > String.length haystack then false
      else if String.sub haystack index needle_length = needle then true
      else from (index + 1)
    in
    from 0
  in
  let document = document_block ~media_type:"application/pdf" ~source:(Base64 "UERG") in
  let audio = audio_block ~media_type:"wav" ~source:(Base64 "QVVE") in
  (* The B-1 residual scenario: an Image and a Document/Audio share one tool
     result, so [with_image_followups] projects all of them onto the media
     follow-up turn — unless the unrepresentable ones are degraded first. *)
  let image = image_block ~media_type:"image/png" ~source:(Base64 "cG5n") in
  let result blocks =
    ToolResult { tool_use_id = "a"; content = "read a"; outcome = Tool_succeeded
               ; json = None; content_blocks = blocks }
  in
  let messages =
    [ msg User [ Text "Inspect the artifact" ]
    ; msg Assistant [ ToolUse { id = "a"; name = "Read"; input = `Assoc [] } ]
    ; msg Tool [ result (Some [ Text "the artifact"; image; document; audio ]) ] ]
  in
  let doc_omission =
    "[document omitted: this model does not accept document input (media_type application/pdf)]"
  in
  let audio_omission =
    "[audio omitted: this model does not accept audio input (media_type wav)]"
  in
  let has_part_field field item =
    match item |> member "content" with
    | `List parts -> List.exists (fun part -> part |> member field <> `Null) parts
    | _ -> false
  in
  let wire_roles body =
    List.map (fun item -> item |> member "role" |> to_string)
      (body |> member "messages" |> to_list)
  in
  (* The degrader itself: nested tool-result audio is rewritten, counted, and
     named on the canonical tool content; a capable model's history passes
     through untouched. *)
  let degraded_messages, degraded_count =
    Api_common.degrade_audio_messages ~supports_audio_input:false messages
  in
  check_int "one audio degraded" 1 degraded_count;
  check_bool "placeholder replaces the nested audio" true
    (match (List.nth degraded_messages 2).content with
     | [ ToolResult { content_blocks = Some [ Text _; _; _; Text text ]; _ } ] ->
       text = audio_omission
     | _ -> false);
  check_bool "canonical tool content names the audio omission" true
    (match (List.nth degraded_messages 2).content with
     | [ ToolResult { content; _ } ] -> content = "read a\n" ^ audio_omission
     | _ -> false);
  let capable_messages, capable_count =
    Api_common.degrade_audio_messages ~supports_audio_input:true messages
  in
  check_int "capable model degrades nothing" 0 capable_count;
  check_bool "capable audio history is untouched" true (capable_messages = messages);
  (* The document degrader gates on the DECLARED capability, not on the wire
     form alone: an unrepresentable wire degrades regardless, and every
     representable wire form still degrades unless the model declares
     [supports_document_input] — the B-1 contract this repair preserves. *)
  let doc_messages, doc_count =
    Api_common.degrade_document_messages
      ~wire_form:Api_common.Document_unrepresentable
      ~supports_document_input:false messages
  in
  check_int "one document degraded" 1 doc_count;
  check_bool "placeholder replaces the nested document" true
    (match (List.nth doc_messages 2).content with
     | [ ToolResult { content_blocks = Some [ Text _; _; Text text; _ ]; _ } ] ->
       text = doc_omission
     | _ -> false);
  let file_part_messages, file_part_count =
    Api_common.degrade_document_messages
      ~wire_form:Api_common.Document_input_file_part
      ~supports_document_input:false messages
  in
  check_int "file-part wire degrades without declared capability" 1
    file_part_count;
  check_bool "file-part wire names the document omission" true
    (match (List.nth file_part_messages 2).content with
     | [ ToolResult { content_blocks = Some [ Text _; _; Text text; _ ]; _ } ] ->
       text = doc_omission
     | _ -> false);
  let inline_messages, inline_count =
    Api_common.degrade_document_messages
      ~wire_form:Api_common.Document_inline_data
      ~supports_document_input:false messages
  in
  check_int "inline-data wire degrades without declared capability" 1
    inline_count;
  let declared_messages, declared_count =
    Api_common.degrade_document_messages
      ~wire_form:Api_common.Document_input_file_part
      ~supports_document_input:true messages
  in
  check_int "declared capability degrades nothing" 0 declared_count;
  check_bool "declared-capability history untouched" true
    (declared_messages = messages);
  (* OpenAI production boundary: a row that declares image but neither
     document nor audio must not receive the tool result's file/input_audio
     parts; both omissions are named instead. *)
  let text_only_caps =
    { Capabilities.openai_compat_chat_capabilities with
      supports_document_input = false; supports_audio_input = false }
  in
  let openai_config =
    Provider_config.make
      ~kind:OpenAI_compat ~model_id:"tool-doc-audio-text-only"
      ~base_url:"https://codec.test" ~request_path:"/v1/chat/completions"
      ~max_tokens:128
      ~model_capabilities_override:text_only_caps
      ()
  in
  let body =
    Backend_openai_request.build_request ~config:openai_config ~messages ()
    |> Yojson.Safe.from_string
  in
  check_bool "text-only wire carries no file part" true
    (not (List.exists (has_part_field "file") (body |> member "messages" |> to_list)));
  check_bool "text-only wire carries no input_audio" true
    (not (List.exists (has_part_field "input_audio")
            (body |> member "messages" |> to_list)));
  check_bool "document omission is named on the OpenAI wire" true
    (substring_present (Yojson.Safe.to_string body) doc_omission);
  check_bool "audio omission is named on the OpenAI wire" true
    (substring_present (Yojson.Safe.to_string body) audio_omission);
  check_bool "media turn projects the image only, omissions named in tool content" true
    (wire_roles body = [ "user"; "assistant"; "tool"; "user" ]);
  (* Declared capability keeps both native parts on the same boundary. *)
  let media_caps =
    { Capabilities.openai_compat_chat_capabilities with
      supports_document_input = true; supports_audio_input = true }
  in
  let openai_media_config =
    Provider_config.make
      ~kind:OpenAI_compat ~model_id:"tool-doc-audio-capable"
      ~base_url:"https://codec.test" ~request_path:"/v1/chat/completions"
      ~max_tokens:128
      ~model_capabilities_override:media_caps
      ()
  in
  let media_body =
    Backend_openai_request.build_request ~config:openai_media_config
      ~messages ()
    |> Yojson.Safe.from_string
  in
  check_bool "capable wire still carries the document" true
    (match wire_roles media_body with
     | [ _; _; _; "user" ] -> true
     | _ -> false);
  check_bool "capable wire's media turn still carries the file part" true
    (List.exists (has_part_field "file") (media_body |> member "messages" |> to_list));
  check_bool "capable wire's media turn still carries input_audio" true
    (List.exists (has_part_field "input_audio")
       (media_body |> member "messages" |> to_list));
  (* Gemini production boundary: when capabilities are absent, both document
     and audio must degrade with named omissions. *)
  let gemini_config =
    Provider_config.make
      ~kind:Gemini ~model_id:"tool-doc-audio-text-only-gemini"
      ~base_url:"https://generativelanguage.googleapis.com/v1beta"
      ~max_tokens:128
      ~model_capabilities_override:
        { Capabilities.gemini_capabilities with
          supports_image_input = false
        ; supports_audio_input = false
        ; supports_document_input = false }
      ()
  in
  let gemini_body =
    Backend_gemini.build_request ~config:gemini_config ~messages ()
  in
  check_bool "Gemini wire carries no inlineData for document/audio" true
    (not (substring_present gemini_body "inlineData"));
  check_bool "document omission is named on the Gemini wire" true
    (substring_present gemini_body doc_omission);
  check_bool "audio omission is named on the Gemini wire" true
    (substring_present gemini_body audio_omission);
  (* When Gemini declares document capability, native inlineData is preserved. *)
  let gemini_doc_config =
    Provider_config.make
      ~kind:Gemini ~model_id:"tool-doc-capable-gemini"
      ~base_url:"https://generativelanguage.googleapis.com/v1beta"
      ~max_tokens:128
      ~model_capabilities_override:
        { Capabilities.gemini_capabilities with
          supports_image_input = true
        ; supports_audio_input = false
        ; supports_document_input = true }
      ()
  in
  let gemini_doc_body =
    Backend_gemini.build_request ~config:gemini_doc_config ~messages ()
  in
  check_bool "capable Gemini wire preserves document inlineData" true
    (substring_present gemini_doc_body "inlineData");
  check_bool "document omission is not named on capable Gemini wire" true
    (not (substring_present gemini_doc_body doc_omission));
  check_bool "canonical document+audio history unchanged" true
    (match (List.nth messages 2).content with
     | [ ToolResult { content_blocks = Some [ _; Image _; Document _; Audio _ ]; _ } ] ->
       true
     | _ -> false)
;;

let test_openai_tool_reference_falls_back_to_result_text () =
  let message =
    msg
      Tool
      [ ToolResult
          { tool_use_id = "load-1"
          ; content = "now callable:\n- masc_board_list"
          ; outcome = Tool_succeeded
          ; json = None
          ; content_blocks = Some [ ToolReference { tool_name = "masc_board_list" } ]
          }
      ]
  in
  match Serialize.openai_messages_of_message message with
  | [ json ] ->
    check_string
      "existing result text remains"
      "now callable:\n- masc_board_list"
      (Yojson.Safe.Util.(json |> member "content" |> to_string))
  | _ -> Alcotest.fail "expected one OpenAI tool message"
;;

let test_openai_responses_mixed_reference_image_falls_back_to_text () =
  let config =
    Provider_config.make
      ~kind:OpenAI_compat
      ~model_id:"mixed-reference-model"
      ~base_url:""
      ~max_tokens:128
      ()
  in
  let message =
    msg
      Tool
      [ ToolResult
          { tool_use_id = "load-1"
          ; content = "now callable:\n- masc_board_list"
          ; outcome = Tool_succeeded
          ; json = None
          ; content_blocks =
              Some
                [ ToolReference { tool_name = "masc_board_list" }
                ; Image { media_type = "image/png"; source = Base64 "aGVsbG8=" }
                ]
          }
      ]
  in
  let body = Backend_openai_responses.build_request ~config ~messages:[ message ] () in
  let output =
    Yojson.Safe.from_string body
    |> Yojson.Safe.Util.member "input"
    |> Yojson.Safe.Util.index 0
    |> Yojson.Safe.Util.member "output"
  in
  Alcotest.(check string)
    "mixed reference and image keep the canonical text"
    "now callable:\n- masc_board_list"
    (Yojson.Safe.Util.to_string output)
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
  check_bool "prompt_cache_retention_of_string roundtrip" true
    (Provider_config.prompt_cache_retention_of_string "in_memory"
     = Some Provider_config.Prompt_cache_in_memory
     && Provider_config.prompt_cache_retention_of_string "24h"
        = Some Provider_config.Prompt_cache_24h
     && Provider_config.prompt_cache_retention_of_string "1h" = None
     && Provider_config.prompt_cache_retention_of_string "5m" = None);
  check_bool "responses_truncation_of_string roundtrip" true
    (Provider_config.responses_truncation_of_string "auto"
     = Some Provider_config.Truncation_auto
     && Provider_config.responses_truncation_of_string "disabled"
        = Some Provider_config.Truncation_disabled
     && Provider_config.responses_truncation_of_string "truncate" = None)
;;

let () =
  Alcotest.run
    "backend_openai_codec"
    [ ( "serialize"
      , [ Alcotest.test_case "tool reference falls back to result text" `Quick
            test_openai_tool_reference_falls_back_to_result_text
        ; Alcotest.test_case "mixed reference and image falls back to result text" `Quick
            test_openai_responses_mixed_reference_image_falls_back_to_text
        ; Alcotest.test_case "tool PNG followups keep parallel batch order" `Quick
            test_tool_image_followups_preserve_batch_order
        ; Alcotest.test_case "Ollama tool media retains occurrence ownership" `Quick
            test_ollama_tool_media_occurrence_ownership
        ; Alcotest.test_case "tool images degrade without declared capability" `Quick
            test_tool_image_degrades_without_declared_capability
        ; Alcotest.test_case
            "tool document+audio degrade without declared capability"
            `Quick
            test_tool_document_audio_degrade_without_declared_capability
        ; Alcotest.test_case
            "content parts cover modalities"
            `Quick
            test_content_parts_cover_modalities
        ; Alcotest.test_case
            "content parts carry url and file_id reference carriers"
            `Quick
            test_content_parts_reference_carriers
        ; Alcotest.test_case
            "openai user text/tool/empty"
            `Quick
            test_openai_user_messages_reject_tool_result_and_drop_empty
        ; Alcotest.test_case "user text projection" `Quick test_user_text_projection
        ; Alcotest.test_case
            "non-base64 media source fail-closed"
            `Quick
            test_non_base64_media_source_fails_closed
        ; Alcotest.test_case
            "wire adjacency: nudged tool turn"
            `Quick
            test_wire_adjacency_nudged_tool_turn
        ; Alcotest.test_case
            "multimodal ordering policies"
            `Quick
            test_user_multimodal_preserve_and_visual_first
        ; Alcotest.test_case
            "ollama native multimodal variants"
            `Quick
            test_ollama_native_multimodal_variants
        ; Alcotest.test_case
            "assistant tool calls provider variants"
            `Quick
            test_assistant_tool_calls_openai_ollama_and_glm
        ; Alcotest.test_case
            "system and tool roles"
            `Quick
            test_system_and_tool_role_messages
        ; Alcotest.test_case
            "Kimi replay preserves historical reasoning"
            `Quick
            test_kimi_replay_trace_preserves_all_historical_reasoning
        ; Alcotest.test_case
            "tool choice and schema conversion"
            `Quick
            test_tool_choice_and_tool_schema_conversion
        ; Alcotest.test_case
            "wire encoder is the admissible one"
            `Quick
            test_wire_encoder_is_the_admissible_one
        ; Alcotest.test_case
            "ignored block variants"
            `Quick
            test_serializer_ignored_block_variants
        ; Alcotest.test_case
            "tool schema rejects invalid current shape"
            `Quick
            test_tool_schema_rejects_invalid_current_shape
        ; Alcotest.test_case
            "parallel_tool_calls fields SSOT"
            `Quick
            test_parallel_tool_calls_fields
        ] )
    ; ( "parse"
      , [ Alcotest.test_case "an error finish is a provider error" `Quick
            test_parse_error_finish_is_a_provider_error
        ; Alcotest.test_case "a top-level error declares its status" `Quick
            test_parse_top_level_error_declares_status
        ; Alcotest.test_case "reported cost survives sync and stream accounting" `Quick
            test_reported_openai_cost_reaches_sync_and_stream_usage
        ; Alcotest.test_case "partial streaming usage preserves counter presence" `Quick
            test_partial_stream_usage_preserves_counter_presence
        ; Alcotest.test_case "usage fallbacks" `Quick test_usage_openai_fallbacks
        ; Alcotest.test_case
            "usage cache_write, reasoning_tokens, and upstream_provider"
            `Quick
            test_usage_cache_write_reasoning_and_upstream_provider
        ; Alcotest.test_case
            "gateway-reported spend in usage.opencode"
            `Quick
            test_parse_gateway_reported_spend
        ; Alcotest.test_case
            "text list reasoning and reported telemetry"
            `Quick
            test_parse_text_list_reasoning_and_reported_telemetry
        ; Alcotest.test_case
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
        ; Alcotest.test_case
            "error default message"
            `Quick
            test_parse_error_default_message
        ; Alcotest.test_case "empty context overflow keeps recovery" `Quick
            test_empty_context_overflow_keeps_recovery
        ; Alcotest.test_case "empty unknown stop keeps unattributed failure" `Quick
            test_empty_unknown_stop_keeps_unattributed_failure
        ; Alcotest.test_case "empty unmatched tools keep failure" `Quick
            test_empty_unmatched_tools_keep_failure
        ; Alcotest.test_case "other empty stops keep failure" `Quick
            test_other_empty_stops_keep_failure
        ; Alcotest.test_case "content-free policy and truncation remain responses" `Quick
            test_content_free_policy_and_truncation_remain_responses
        ; Alcotest.test_case
            "edge text shapes and telemetry"
            `Quick
            test_parse_edge_shapes_for_text_and_telemetry
        ] )
    ; ( "responses"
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
            "cache_session_wire emission and key validation"
            `Quick
            test_cache_session_wire_emission_and_validation
        ; Alcotest.test_case
            "responses developer carrier, previous_response_id guard, and explicit cache opt-out"
            `Quick
            test_responses_developer_carrier_and_explicit_cache_opt_out
        ; Alcotest.test_case
            "responses pre-System_context explicit prompt_cache_breakpoint"
            `Quick
            test_responses_pre_system_context_explicit_breakpoint
        ; Alcotest.test_case
            "openrouter top-level cache_control and 1h write pricing"
            `Quick
            test_openrouter_top_level_cache_control_and_1h_pricing
        ; Alcotest.test_case
            "openrouter provider routing filter serialization"
            `Quick
            test_openrouter_provider_routing_filter_serialization
        ; Alcotest.test_case
            "openrouter pre-System_context breakpoints and gpt explicit opt-out"
            `Quick
            test_openrouter_pre_ext_breakpoints_and_gpt_explicit_opt_out
        ; Alcotest.test_case
            "llama-server timings.cache_n fallback and OpenRouter BYOK cost"
            `Quick
            test_llama_server_timings_cache_n_and_openrouter_byok_cost
        ; Alcotest.test_case
            "build request text.format json_schema"
            `Quick
            test_responses_build_request_uses_text_format_json_schema
        ; Alcotest.test_case
            "build request text.format json_object"
            `Quick
            test_responses_build_request_uses_text_format_json_object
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
;;
