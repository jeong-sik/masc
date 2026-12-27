open Agent_core_test_deps
open Llm_provider
open Types
open Backend_openai

let effective_tool_choice = Backend_openai_request.effective_tool_choice

let openai_content_parts_of_blocks =
  Backend_openai_serialize.openai_content_parts_of_blocks
;;

(* Test-only copy of preset numerics (SSOT F6): replace with a catalog
   lookup in the same step that sets the presets to [None]. *)
let deepseek_v4_capabilities =
  { Capabilities.openai_compat_chat_capabilities with
    max_context_tokens = Some 1_000_000
  ; max_output_tokens = Some 384_000
  ; supports_tools = true
  ; supports_tool_choice = true
  ; supports_required_tool_choice = false
  ; supports_named_tool_choice = false
  ; supports_reasoning = true
  ; accepted_reasoning_efforts = Some [ Reasoning_effort.High; Reasoning_effort.Max ]
  ; thinking_control_format = Capabilities.Thinking_object
  ; supports_response_format_json = true
  ; supports_native_streaming = true
  ; supports_prompt_caching = false
  }
;;

let declared_deepseek_config ?enable_thinking ?reasoning_effort model_id =
  Provider_config.make
    ~kind:OpenAI_compat
    ~model_id
    ~base_url:"https://provider.example.invalid"
    ?enable_thinking
    ?reasoning_effort
    ~model_capabilities_override:deepseek_v4_capabilities
    ()
;;

let json_object_missing_key key json =
  match Yojson.Safe.Util.to_assoc json with
  | fields -> not (List.exists (fun (k, _) -> k = key) fields)
  | exception Yojson.Safe.Util.Type_error _ -> false
;;

(* ollama.com/v1 serves deepseek-v4-flash:0731 over chat/completions, and a
   live probe (2026-08-24) shows the endpoint honours reasoning_effort: "none"
   returns an empty reasoning field and 2 completion tokens where an
   uncontrolled request returns 54 reasoning characters and 17. Declaring
   No_thinking_control instead leaves masc with nothing to emit, so the model
   reasons on every turn with no way to stop it. These two tests hold the
   difference between the two declarations. *)
let ollama_cloud_reasoning_effort_capabilities =
  { Capabilities.openai_compat_chat_capabilities with
    supports_reasoning = true
  ; thinking_control_format = Capabilities.Reasoning_effort
  ; accepted_reasoning_efforts = Some [ Reasoning_effort.None_; Reasoning_effort.High ]
  }
;;

let ollama_cloud_no_thinking_control_capabilities =
  { ollama_cloud_reasoning_effort_capabilities with
    thinking_control_format = Capabilities.No_thinking_control
  }
;;

let ollama_cloud_config ~capabilities ?reasoning_effort () =
  Provider_config.make
    ~kind:OpenAI_compat
    ~model_id:"deepseek-v4-flash:0731"
    ~base_url:"https://ollama.com/v1"
    ?reasoning_effort
    ~model_capabilities_override:capabilities
    ()
;;

let rules =
  [ holds "tool_choice_to_openai_json Auto" (fun () ->
      tool_choice_to_openai_json Auto = `String "auto")
  ; holds "tool_choice_to_openai_json Any" (fun () ->
      tool_choice_to_openai_json Any = `String "required")
  ; holds "tool_choice_to_openai_json None_" (fun () ->
      tool_choice_to_openai_json None_ = `String "none")
  ; holds "tool_choice_to_openai_json Tool name" (fun () ->
      let result = tool_choice_to_openai_json (Tool "my_tool") in
      let open Yojson.Safe.Util in
      result |> member "type" |> to_string = "function"
      && result |> member "function" |> member "name" |> to_string = "my_tool")
  ; holds "glm rejects named forced tool_choice" (fun () ->
      let cfg =
        Provider_config.make
          ~kind:Provider_config.Glm
          ~model_id:"glm-5"
          ~base_url:"https://api.z.ai/api/paas/v4"
          ~tool_choice:(Tool "calculator")
          ()
      in
      match effective_tool_choice cfg with
      | exception Invalid_argument msg ->
        String.starts_with
          ~prefix:"Backend_openai_request.effective_tool_choice: glm model"
          msg
      | _ -> false)
  ; holds "glm passes tool_choice any through (no coerce)" (fun () ->
      let cfg =
        Provider_config.make
          ~kind:Provider_config.Glm
          ~model_id:"glm-5"
          ~base_url:"https://api.z.ai/api/paas/v4"
          ~tool_choice:Any
          ()
      in
      effective_tool_choice cfg = Some (`String "required"))
  ; holds "glm drops tool_choice none" (fun () ->
      let cfg =
        Provider_config.make
          ~kind:Provider_config.Glm
          ~model_id:"glm-5"
          ~base_url:"https://api.z.ai/api/paas/v4"
          ~tool_choice:None_
          ()
      in
      effective_tool_choice cfg = None)
  ; holds "glm drops tools when tool_choice none" (fun () ->
      let cfg =
        Provider_config.make
          ~kind:Provider_config.Glm
          ~model_id:"glm-5"
          ~base_url:"https://api.z.ai/api/paas/v4"
          ~tool_choice:None_
          ()
      in
      let tool_json =
        `Assoc
          [ "name", `String "calculator"
          ; "description", `String "math"
          ; "input_schema", `Assoc [ "type", `String "object" ]
          ]
      in
      let json =
        build_request ~config:cfg ~messages:[] ~tools:[ tool_json ] ()
        |> Yojson.Safe.from_string
      in
      let open Yojson.Safe.Util in
      let assoc = to_assoc json in
      (not (List.mem_assoc "tool_choice" assoc)) && not (List.mem_assoc "tools" assoc))
  (* === Capability-gated sampling param tests (agent-core boundary) === *)
  ; holds "glm drops min_p when model does not support it" (fun () ->
      (* Glm's glm_capabilities inherits supports_min_p = false from
         default_capabilities.  Even when the caller sets min_p explicitly
         (via higher-level config inheritance or agent default), backend_openai must
         omit it from the wire body — ZAI rejects the request with
         "property 'min_p' is unsupported". *)
      let cfg =
        Provider_config.make
          ~kind:Provider_config.Glm
          ~model_id:"glm-5.1"
          ~base_url:"https://api.z.ai/api/paas/v4"
          ~min_p:0.05
          ()
      in
      let json = build_request ~config:cfg ~messages:[] () |> Yojson.Safe.from_string in
      let open Yojson.Safe.Util in
      not (List.mem_assoc "min_p" (to_assoc json)))
  ; holds "glm drops top_k when model does not support it" (fun () ->
      let cfg =
        Provider_config.make
          ~kind:Provider_config.Glm
          ~model_id:"glm-5.1"
          ~base_url:"https://api.z.ai/api/paas/v4"
          ~top_k:40
          ()
      in
      let json = build_request ~config:cfg ~messages:[] () |> Yojson.Safe.from_string in
      let open Yojson.Safe.Util in
      not (List.mem_assoc "top_k" (to_assoc json)))
  ; holds "ollama preserves min_p (llama.cpp supports it)" (fun () ->
      (* qwen3 via Ollama has supports_min_p = true in provider_m_capabilities.
         The capability-gated path must still pass min_p through for
         providers that do support it. *)
      let cfg =
        Provider_config.make
          ~kind:Provider_config.Ollama
          ~model_id:"qwen3.5:35b-a3b-nvfp4"
          ~base_url:"http://127.0.0.1:11434"
          ~min_p:0.05
          ()
      in
      let json = build_request ~config:cfg ~messages:[] () |> Yojson.Safe.from_string in
      let open Yojson.Safe.Util in
      match json |> member "min_p" with
      | `Float f -> Float.abs (f -. 0.05) < 1e-6
      | _ -> false)
  ; holds "tool_calls_to_openai_json extracts ToolUse blocks" (fun () ->
      let blocks =
        [ Text "hello"; ToolUse { id = "tc1"; name = "fn1"; input = `Assoc [ "x", `Int 1 ] } ]
      in
      let result = tool_calls_to_openai_json blocks in
      List.length result = 1)
  ; holds "tool_calls_to_openai_json empty for no tool_use" (fun () ->
      tool_calls_to_openai_json [ Text "no tools" ] = [])
  ; holds "openai_content_parts_of_blocks filters text and image" (fun () ->
      let blocks =
        [ Text "hello"
        ; Thinking { signature = None; content = "..." }
        ; ToolUse { id = "tc1"; name = "fn"; input = `Null }
        ]
      in
      let result = openai_content_parts_of_blocks blocks in
      List.length result = 1)
  ; holds "usage_of_openai_json parses usage" (fun () ->
      let json =
        `Assoc [ "usage", `Assoc [ "prompt_tokens", `Int 100; "completion_tokens", `Int 50 ] ]
      in
      match usage_of_openai_json json with
      | Some u -> u.input_tokens = 100 && u.output_tokens = 50
      | None -> false)
  ; holds "usage_of_openai_json null usage returns None" (fun () ->
      let json = `Assoc [ "usage", `Null ] in
      usage_of_openai_json json = None)
  ; holds "usage_of_openai_json missing usage returns None" (fun () ->
      let json = `Assoc [] in
      usage_of_openai_json json = None)
  ; holds "usage_of_openai_json with cached_tokens" (fun () ->
      let json =
        `Assoc
          [ ( "usage"
            , `Assoc
                [ "prompt_tokens", `Int 100
                ; "completion_tokens", `Int 50
                ; "prompt_tokens_details", `Assoc [ "cached_tokens", `Int 30 ]
                ] )
          ]
      in
      match usage_of_openai_json json with
      | Some u -> u.cache_read_input_tokens = 30
      | None -> false)
  ; holds "parse_openai_response_result basic text response" (fun () ->
      let json_str =
        Yojson.Safe.to_string
          (`Assoc
              [ "id", `String "chatcmpl-1"
              ; "model", `String "gpt-4"
              ; ( "choices"
                , `List
                    [ `Assoc
                        [ "finish_reason", `String "stop"
                        ; "message", `Assoc [ "content", `String "Hello world" ]
                        ]
                    ] )
              ])
      in
      match parse_openai_response_result json_str with
      | Ok resp ->
        resp.id = "chatcmpl-1" && resp.model = "gpt-4" && resp.stop_reason = EndTurn
      | Error _ -> false)
  ; holds "parse_openai_response_result tool calls" (fun () ->
      let json_str =
        Yojson.Safe.to_string
          (`Assoc
              [ "id", `String "cmpl-2"
              ; "model", `String "gpt-4"
              ; ( "choices"
                , `List
                    [ `Assoc
                        [ "finish_reason", `String "tool_calls"
                        ; ( "message"
                          , `Assoc
                              [ "content", `Null
                              ; ( "tool_calls"
                                , `List
                                    [ `Assoc
                                        [ "id", `String "call_1"
                                        ; "type", `String "function"
                                        ; ( "function"
                                          , `Assoc
                                              [ "name", `String "get_weather"
                                              ; "arguments", `String "{\"city\":\"Seoul\"}"
                                              ] )
                                        ]
                                    ] )
                              ] )
                        ]
                    ] )
              ])
      in
      match parse_openai_response_result json_str with
      | Ok resp -> resp.stop_reason = StopToolUse
      | Error _ -> false)
  ; holds "parse_openai_response_result max_tokens stop reason" (fun () ->
      let json_str =
        Yojson.Safe.to_string
          (`Assoc
              [ "id", `String "cmpl-3"
              ; "model", `String "m"
              ; ( "choices"
                , `List
                    [ `Assoc
                        [ "finish_reason", `String "length"
                        ; "message", `Assoc [ "content", `String "truncated" ]
                        ]
                    ] )
              ])
      in
      match parse_openai_response_result json_str with
      | Ok resp -> resp.stop_reason = MaxTokens
      | Error _ -> false)
  ; holds "parse_openai_response_result error returns Error" (fun () ->
      let json_str =
        Yojson.Safe.to_string
          (`Assoc [ "error", `Assoc [ "message", `String "rate limited" ] ])
      in
      match parse_openai_response_result json_str with
      | Error (Backend_openai_parse.Provider_error { message; _ }) -> message = "rate limited"
      | Error (Backend_openai_parse.Unreadable_response _)
      | Error (Backend_openai_parse.Empty_completion _) -> false
      | Ok _ -> false)
  ; holds "openai_messages_of_message user text" (fun () ->
      let msg =
        { origin = Types.Conversation;  role = User
        ; content = [ Text "hello" ]
        ; name = None
        ; tool_call_id = None
        ; metadata = []
        }
      in
      let result = openai_messages_of_message msg in
      List.length result = 1)
  ; holds "openai_messages_of_message rejects user with tool_result" (fun () ->
      let msg =
        { origin = Types.Conversation;  role = User
        ; content =
            [ Text "follow up"
            ; ToolResult
                { tool_use_id = "tc1"
                ; content = "result"
                ; outcome = Tool_succeeded
                ; json = None
                ; content_blocks = None
                }
            ]
        ; name = None
        ; tool_call_id = None
        ; metadata = []
        }
      in
      match openai_messages_of_message msg with
      | _ -> false
      | exception Invalid_argument message ->
        String.equal
          message
          "Backend_openai_serialize.openai_messages_of_message: ToolResult requires role tool")
  ; holds "build_request rejects ToolResult outside role Tool" (fun () ->
      let cfg =
        Provider_config.make
          ~kind:Provider_config.Glm
          ~model_id:"glm-5.1"
          ~base_url:"https://api.z.ai/api/paas/v4"
          ()
      in
      let messages =
        [ { origin = Types.Conversation;  role = Assistant
          ; content = [ Text "hello" ]
          ; name = None
          ; tool_call_id = None
          ; metadata = []
          }
        ; { origin = Types.Conversation;  role = User
          ; content =
              [ Text "follow up"
              ; ToolResult
                  { tool_use_id = "orphan-id"
                  ; content = "stale"
                  ; outcome = Tool_succeeded
                  ; json = None
                  ; content_blocks = None
                  }
              ]
          ; name = None
          ; tool_call_id = None
          ; metadata = []
          }
        ]
      in
      match build_request ~config:cfg ~messages () with
      | _ -> false
      | exception Invalid_argument message ->
        String.equal
          message
          "Backend_openai_serialize.openai_messages_of_message: ToolResult requires role tool")
  ; holds "openai_messages_of_message assistant with tool_calls" (fun () ->
      let msg =
        { origin = Types.Conversation;  role = Assistant
        ; content = [ ToolUse { id = "tc1"; name = "fn"; input = `Assoc [] } ]
        ; name = None
        ; tool_call_id = None
        ; metadata = []
        }
      in
      let result = openai_messages_of_message msg in
      List.length result = 1)
  ; holds "openai_messages_of_message system" (fun () ->
      let msg =
        { origin = Types.Conversation;  role = System
        ; content = [ Text "system prompt" ]
        ; name = None
        ; tool_call_id = None
        ; metadata = []
        }
      in
      let result = openai_messages_of_message msg in
      List.length result = 1)
  ; holds "openai_messages_of_message user empty content" (fun () ->
      let msg =
        { origin = Types.Conversation;  role = User; content = []; name = None; tool_call_id = None; metadata = [] }
      in
      let result = openai_messages_of_message msg in
      result = [])
  ; holds "openai_messages_of_message user with image" (fun () ->
      let msg =
        { origin = Types.Conversation;  role = User
        ; content =
            [ Image { media_type = "image/png"; source = Types.Base64 "abc123" }
            ; Text "describe this"
            ]
        ; name = None
        ; tool_call_id = None
        ; metadata = []
        }
      in
      let result = openai_messages_of_message msg in
      List.length result = 1)
  ; holds "openai_messages_of_message user with document" (fun () ->
      let msg =
        { origin = Types.Conversation;  role = User
        ; content =
            [ Document
                { media_type = "application/pdf"; source = Types.Base64 "abc" }
            ]
        ; name = None
        ; tool_call_id = None
        ; metadata = []
        }
      in
      let result = openai_messages_of_message msg in
      List.length result = 1)
  ; holds "openai_messages_of_message user with audio" (fun () ->
      let msg =
        { origin = Types.Conversation;  role = User
        ; content =
            [ Audio
                { media_type = "audio/wav"; source = Types.Base64 "audiodata" }
            ]
        ; name = None
        ; tool_call_id = None
        ; metadata = []
        }
      in
      let result = openai_messages_of_message msg in
      List.length result = 1)
  ; holds "openai_messages_of_message assistant text only" (fun () ->
      let msg =
        { origin = Types.Conversation;  role = Assistant
        ; content = [ Text "hello" ]
        ; name = None
        ; tool_call_id = None
        ; metadata = []
        }
      in
      let result = openai_messages_of_message msg in
      let json = List.hd result in
      let open Yojson.Safe.Util in
      json |> member "content" |> to_string = "hello")
  ; holds "openai_messages_of_message assistant excludes reasoning from content" (fun () ->
      let msg =
        { origin = Types.Conversation;  role = Assistant
        ; content =
            [ Thinking { signature = None; content = "hidden chain of thought" }
            ; Text "final answer"
            ]
        ; name = None
        ; tool_call_id = None
        ; metadata = []
        }
      in
      let result = openai_messages_of_message msg in
      let json = List.hd result in
      let open Yojson.Safe.Util in
      json |> member "content" |> to_string = "final answer"
      && json |> member "reasoning_content" = `Null)
  ; holds "openai_messages_of_message assistant blank text with tool_calls" (fun () ->
      let msg =
        { origin = Types.Conversation;  role = Assistant
        ; content = [ Text ""; ToolUse { id = "tc1"; name = "fn"; input = `Assoc [] } ]
        ; name = None
        ; tool_call_id = None
        ; metadata = []
        }
      in
      let result = openai_messages_of_message msg in
      let json = List.hd result in
      let open Yojson.Safe.Util in
      json |> member "content" = `Null)
  ; holds "openai_messages_of_message Tool role with ToolResult" (fun () ->
      let msg =
        { origin = Types.Conversation;  role = Tool
        ; content =
            [ ToolResult
                { tool_use_id = "tc1"
                ; content = "result data"
                ; outcome = Tool_succeeded
                ; json = None
                ; content_blocks = None
                }
            ]
        ; name = None
        ; tool_call_id = None
        ; metadata = []
        }
      in
      let result = openai_messages_of_message msg in
      List.length result = 1
      &&
      let json = List.hd result in
      let open Yojson.Safe.Util in
      json |> member "role" |> to_string = "tool")
  ; holds "openai_messages_of_message rejects Tool role without ToolResult" (fun () ->
      let msg =
        { origin = Types.Conversation;  role = Tool
        ; content = [ Text "fallback" ]
        ; name = None
        ; tool_call_id = None
        ; metadata = []
        }
      in
      match openai_messages_of_message msg with
      | _ -> false
      | exception Invalid_argument message ->
        String.equal
          message
          "Backend_openai_serialize.openai_messages_of_message: role tool requires one or \
       more ToolResult blocks and no other content")
  ; holds "response_format_to_openai_json wraps raw json schema" (fun () ->
      let schema =
        `Assoc
          [ "type", `String "object"
          ; "properties", `Assoc [ "answer", `Assoc [ "type", `String "string" ] ]
          ]
      in
      match response_format_to_openai_json (Types.JsonSchema (Types.Raw_schema schema)) with
      | Some json ->
        let open Yojson.Safe.Util in
        json |> member "type" |> to_string = "json_schema"
        && json |> member "json_schema" |> member "name" |> to_string = "structured_output"
        && json
           |> member "json_schema"
           |> member "schema"
           |> member "type"
           |> to_string
           = "object"
      | None -> false)
  ; holds "response_format_to_openai_json preserves named schema envelope" (fun () ->
      let schema =
        Types.Named_schema
          { name = "math_response"
          ; strict = Some true
          ; description = None
          ; schema =
              `Assoc
                [ "type", `String "object"
                ; "properties", `Assoc [ "answer", `Assoc [ "type", `String "number" ] ]
                ]
          }
      in
      match response_format_to_openai_json (Types.JsonSchema schema) with
      | Some json ->
        let open Yojson.Safe.Util in
        json |> member "json_schema" |> member "name" |> to_string = "math_response"
        && json |> member "json_schema" |> member "strict" |> to_bool
        && json
           |> member "json_schema"
           |> member "schema"
           |> member "type"
           |> to_string
           = "object"
      | None -> false)
  ; holds "parse_openai_response_result unknown finish_reason" (fun () ->
      let json_str =
        Yojson.Safe.to_string
          (`Assoc
              [ "id", `String "c1"
              ; "model", `String "m"
              ; ( "choices"
                , `List
                    [ `Assoc
                        [ "finish_reason", `String "something_new"
                        ; "message", `Assoc [ "content", `String "text" ]
                        ]
                    ] )
              ])
      in
      match parse_openai_response_result json_str with
      | Ok resp -> resp.stop_reason = Unknown "something_new"
      | Error _ -> false)
  ; holds "parse_openai_response_result end_turn finish_reason" (fun () ->
      let json_str =
        Yojson.Safe.to_string
          (`Assoc
              [ "id", `String "c1"
              ; "model", `String "m"
              ; ( "choices"
                , `List
                    [ `Assoc
                        [ "finish_reason", `String "end_turn"
                        ; "message", `Assoc [ "content", `String "done" ]
                        ]
                    ] )
              ])
      in
      match parse_openai_response_result json_str with
      | Ok resp -> resp.stop_reason = EndTurn
      | Error _ -> false)
  ; holds "parse_openai_response_result null content fails closed (agent-core boundary)" (fun () ->
      let json_str =
        Yojson.Safe.to_string
          (`Assoc
              [ "id", `String "c1"
              ; "model", `String "m"
              ; ( "choices"
                , `List
                    [ `Assoc
                        [ "finish_reason", `String "stop"
                        ; "message", `Assoc [ "content", `Null ]
                        ]
                    ] )
              ])
      in
      (* A 200 with null content and no tool_calls/reasoning is an all-empty
         completion: it now fails closed as [Empty_completion] instead of the old
         [Ok content=[]] that stormed downstream. *)
      match parse_openai_response_result json_str with
      | Error (Backend_openai_parse.Empty_completion e) -> e.stop_reason = EndTurn
      | Error (Backend_openai_parse.Provider_error _)
      | Error (Backend_openai_parse.Unreadable_response _)
      | Ok _ -> false)
  ; holds "parse_openai_response_result blank content with tool_calls stays Ok (agent-core boundary)" (fun () ->
      let json_str =
        Yojson.Safe.to_string
          (`Assoc
              [ "id", `String "c1"
              ; "model", `String "m"
              ; ( "choices"
                , `List
                    [ `Assoc
                        [ "finish_reason", `String "tool_calls"
                        ; ( "message"
                          , `Assoc
                              [ "content", `Null
                              ; ( "tool_calls"
                                , `List
                                    [ `Assoc
                                        [ "id", `String "call_1"
                                        ; "type", `String "function"
                                        ; ( "function"
                                          , `Assoc
                                              [ "name", `String "do_it"
                                              ; "arguments", `String "{}"
                                              ] )
                                        ]
                                    ] )
                              ] )
                        ]
                    ] )
              ])
      in
      (* Blank text WITH tool_calls has content=[ToolUse ..] (non-empty) and must
         NOT trip the empty-completion guard. *)
      match parse_openai_response_result json_str with
      | Ok { content = _ :: _; _ } -> true
      | Ok { content = []; _ } | Error _ -> false)
  ; holds "parse_openai_response_result list content" (fun () ->
      let json_str =
        Yojson.Safe.to_string
          (`Assoc
              [ "id", `String "c1"
              ; "model", `String "m"
              ; ( "choices"
                , `List
                    [ `Assoc
                        [ "finish_reason", `String "stop"
                        ; ( "message"
                          , `Assoc [ "content", `List [ `String "part1"; `String "part2" ] ] )
                        ]
                    ] )
              ])
      in
      match parse_openai_response_result json_str with
      | Ok resp ->
        (match resp.content with
         | [ Text t ] -> String.length t > 0
         | []
         | [ ( Thinking _
             | ReasoningDetails _
             | RedactedThinking _
             | ToolUse _
             | ToolReference _ | ToolResult _
             | Image _
             | Document _
             | Audio _ )
           ]
         | _ :: _ :: _ -> false)
      | Error _ -> false)
  ; holds "parse_openai_response_result list content with assoc text blocks" (fun () ->
      let json_str =
        Yojson.Safe.to_string
          (`Assoc
              [ "id", `String "c1"
              ; "model", `String "m"
              ; ( "choices"
                , `List
                    [ `Assoc
                        [ "finish_reason", `String "stop"
                        ; ( "message"
                          , `Assoc
                              [ ( "content"
                                , `List
                                    [ `Assoc [ "text", `String "block1" ]
                                    ; `Assoc [ "text", `String "block2" ]
                                    ] )
                              ] )
                        ]
                    ] )
              ])
      in
      match parse_openai_response_result json_str with
      | Ok resp ->
        (match resp.content with
         | [ Text t ] -> t = "block1block2"
         | []
         | [ ( Thinking _
             | ReasoningDetails _
             | RedactedThinking _
             | ToolUse _
             | ToolReference _ | ToolResult _
             | Image _
             | Document _
             | Audio _ )
           ]
         | _ :: _ :: _ -> false)
      | Error _ -> false)
  ; holds "parse_openai_response_result with reasoning_content" (fun () ->
      let json_str =
        Yojson.Safe.to_string
          (`Assoc
              [ "id", `String "c1"
              ; "model", `String "deepseek-r1"
              ; ( "choices"
                , `List
                    [ `Assoc
                        [ "finish_reason", `String "stop"
                        ; ( "message"
                          , `Assoc
                              [ "content", `String "answer"
                              ; "reasoning_content", `String "I thought about it"
                              ] )
                        ]
                    ] )
              ])
      in
      match parse_openai_response_result json_str with
      | Ok resp ->
        (* N-of-M followup to PR #1525 (backend_gemini.has_tool_use). Same
           content_block catch-all family — enumerate every variant so a
           future block type can't silently inherit "no thinking". *)
        List.exists
          (fun (block : Types.content_block) ->
             match block with
             | Thinking _ -> true
             | Text _
             | ReasoningDetails _
             | RedactedThinking _
             | ToolUse _
             | ToolReference _ | ToolResult _
             | Image _
             | Document _
             | Audio _ -> false)
          resp.content
      | Error _ -> false)
  ; holds "parse_openai_response_result JSON list wrapping" (fun () ->
      let inner =
        `Assoc
          [ "id", `String "c1"
          ; "model", `String "m"
          ; ( "choices"
            , `List
                [ `Assoc
                    [ "finish_reason", `String "stop"
                    ; "message", `Assoc [ "content", `String "ok" ]
                    ]
                ] )
          ]
      in
      let json_str = Yojson.Safe.to_string (`List [ inner ]) in
      match parse_openai_response_result json_str with
      | Ok resp -> resp.id = "c1"
      | Error _ -> false)
  ; holds "parse_openai_response_result error without message" (fun () ->
      let json_str = Yojson.Safe.to_string (`Assoc [ "error", `Assoc [] ]) in
      match parse_openai_response_result json_str with
      | Error (Backend_openai_parse.Provider_error { message; _ }) ->
        message = "Unknown API error"
      | Error (Backend_openai_parse.Unreadable_response _)
      | Error (Backend_openai_parse.Empty_completion _) -> false
      | Ok _ -> false)
  ; holds "usage_of_openai_json prompt_tokens_details null" (fun () ->
      let json =
        `Assoc
          [ ( "usage"
            , `Assoc
                [ "prompt_tokens", `Int 50
                ; "completion_tokens", `Int 25
                ; "prompt_tokens_details", `Null
                ] )
          ]
      in
      match usage_of_openai_json json with
      | Some u -> u.cache_read_input_tokens = 0
      | None -> false)
  ; holds "openai_content_parts_of_blocks image block" (fun () ->
      let blocks =
        [ Image { media_type = "image/png"; source = Types.Base64 "abc" } ]
      in
      let result = openai_content_parts_of_blocks blocks in
      List.length result = 1)
  ; holds "openai_content_parts_of_blocks document block" (fun () ->
      let blocks =
        [ Document
            { media_type = "application/pdf"; source = Types.Base64 "abc" }
        ]
      in
      let result = openai_content_parts_of_blocks blocks in
      List.length result = 1)
  ; holds "openai_content_parts_of_blocks audio block" (fun () ->
      let blocks =
        [ Audio { media_type = "audio/wav"; source = Types.Base64 "abc" } ]
      in
      let result = openai_content_parts_of_blocks blocks in
      List.length result = 1)
  ; holds "openai_content_parts_of_blocks redacted thinking filtered" (fun () ->
      let blocks = [ RedactedThinking "secret"; Text "visible" ] in
      let result = openai_content_parts_of_blocks blocks in
      List.length result = 1)
  ; holds "openai_content_parts_of_blocks tool_result filtered" (fun () ->
      let blocks =
        [ ToolResult
            { tool_use_id = "t1"
            ; content = "result"
            ; outcome = Tool_succeeded
            ; json = None
            ; content_blocks = None
            }
        ]
      in
      openai_content_parts_of_blocks blocks = [])
  ; holds "build_request includes tool_choice for model with supports_tool_choice=true" (fun () ->
      (* No catalog row names this model, so the deployment declares what it can
         do. Built on the wire's preset rather than the bare defaults: the preset
         carries the OpenAI-compatible request shape this snapshot depends on. *)
      let config =
        Provider_config.make
          ~kind:OpenAI_compat
          ~model_id:"gpt"
          ~base_url:"http://localhost"
          ~tool_choice:Any
          ~model_capabilities_override:
            { (Capabilities.capabilities_of_kind OpenAI_compat) with
              supports_tools = true
            ; supports_tool_choice = true
            ; supports_required_tool_choice = true
            }
          ()
      in
      let body = build_request ~config ~messages:[] () in
      let json = Yojson.Safe.from_string body in
      let open Yojson.Safe.Util in
      json |> member "tool_choice" |> to_string = "required")
  ; holds "build_request rejects forced tool_choice for a declared provider without policy" (fun () ->
      let config =
        Provider_config.make
          ~kind:OpenAI_compat
          ~provider_id:"missing-tool-choice-policy"
          ~model_id:"mystery-xyz-v1"
          ~base_url:"http://localhost"
          ~tool_choice:Any
          ()
      in
      match build_request ~config ~messages:[] () with
      | exception Invalid_argument msg ->
        String.starts_with
          ~prefix:"Backend_openai_request.effective_tool_choice: openai_compat model"
          msg
      | _ -> false)
  ; holds "build_request omits tool_choice when tool_choice=None" (fun () ->
      let config =
        Provider_config.make
          ~kind:OpenAI_compat
          ~model_id:"gpt"
          ~base_url:"http://localhost"
          ()
      in
      let body = build_request ~config ~messages:[] () in
      let json = Yojson.Safe.from_string body in
      json_object_missing_key "tool_choice" json)
  ; holds "glm build_request rejects unsupported forced tool_choice" (fun () ->
      let config =
        Provider_config.make
          ~kind:Provider_config.Glm
          ~model_id:"glm-5.1"
          ~base_url:"https://api.z.ai/api/coding/paas/v4"
          ~tool_choice:(Tool "calc")
          ()
      in
      match build_request ~config ~messages:[] () with
      | exception Invalid_argument msg ->
        String.starts_with
          ~prefix:"Backend_openai_request.effective_tool_choice: glm model"
          msg
      | _ -> false)
  ; holds "build_request rejects named tool_choice when capability-false" (fun () ->
      let config =
        Provider_config.make
          ~kind:OpenAI_compat
          ~model_id:"mystery-xyz-v1"
          ~base_url:"http://localhost"
          ~tool_choice:(Tool "calc")
          ~model_capabilities_override:Capabilities.default_capabilities
          ()
      in
      match build_request ~config ~messages:[] () with
      | exception Invalid_argument msg ->
        String.starts_with
          ~prefix:"Backend_openai_request.effective_tool_choice: openai_compat model"
          msg
      | body ->
        Printf.eprintf
          "expected named tool_choice rejection for capability-false model, got body: %s\n"
          body;
        false)
  ; holds "glm build_request replays reasoning_content under preserved thinking without \
     leaking it into content" (fun () ->
      let config =
        Provider_config.make
          ~kind:Provider_config.Glm
          ~model_id:"glm-5.1"
          ~base_url:"https://api.z.ai/api/coding/paas/v4"
          ~enable_thinking:true
          ~preserve_thinking:true
          ()
      in
      let metadata =
        match Reasoning_dialect.reasoning_source_for_provider_config config with
        | Ok source -> Reasoning_source.metadata source
        | Error detail -> failwith detail
      in
      let messages =
        [ { origin = Types.Conversation;  role = Assistant
          ; content =
              [ Thinking { signature = None; content = "use calculator" }
              ; ToolUse
                  { id = "call_1"; name = "calc"; input = `Assoc [ "expr", `String "2+2" ] }
              ]
          ; name = None
          ; tool_call_id = None
          ; metadata
          }
        ]
      in
      let body = build_request ~config ~messages () |> Yojson.Safe.from_string in
      let open Yojson.Safe.Util in
      let assistant = body |> member "messages" |> index 0 in
      assistant |> member "content" |> to_string = ""
      && assistant |> member "reasoning_content" |> to_string = "use calculator")
  ; holds "build_request uses json_schema response_format" (fun () ->
      let schema =
        `Assoc
          [ "title", `String "Math Response"
          ; "type", `String "object"
          ; "properties", `Assoc [ "answer", `Assoc [ "type", `String "string" ] ]
          ; "required", `List [ `String "answer" ]
          ]
      in
      let config =
        Provider_config.make
          ~kind:OpenAI_compat
          ~model_id:"gpt"
          ~base_url:"https://api.openai.com/v1"
          ~response_format:(JsonSchema (Types.Raw_schema schema))
          ()
      in
      let body = build_request ~config ~messages:[] () |> Yojson.Safe.from_string in
      let open Yojson.Safe.Util in
      body |> member "response_format" |> member "type" |> to_string = "json_schema"
      && body
         |> member "response_format"
         |> member "json_schema"
         |> member "name"
         |> to_string
         = "math_response"
      && body |> member "response_format" |> member "json_schema" |> member "schema" = schema
      && body
         |> member "response_format"
         |> member "json_schema"
         |> member "strict"
         |> to_bool)
  ; holds "explicit json_schema response_format overrides json mode compatibility flag" (fun () ->
      let schema = `Assoc [ "type", `String "object" ] in
      let config =
        Provider_config.make
          ~kind:OpenAI_compat
          ~model_id:"gpt"
          ~base_url:"https://api.openai.com/v1"
          ~response_format:(JsonSchema (Types.Raw_schema schema))
          ()
      in
      let body = build_request ~config ~messages:[] () |> Yojson.Safe.from_string in
      let open Yojson.Safe.Util in
      body |> member "response_format" |> member "type" |> to_string = "json_schema")
  ; holds "anonymous chat serializes forced tool_choice without inventing model policy" (fun () ->
      let config =
        Provider_config.make
          ~kind:OpenAI_compat
          ~model_id:"mystery-xyz-v1"
          ~base_url:"http://localhost"
          ~tool_choice:Any
          ()
      in
      let _, source = Provider_config.resolve_request_capabilities config in
      let body = build_request ~config ~messages:[] () |> Yojson.Safe.from_string in
      Option.is_none (Provider_config.capabilities_for_config_model config)
      && source = Provider_config.Provider_default_capability
      && Yojson.Safe.Util.(body |> member "tool_choice" |> to_string) = "required")
  ; holds "build_request serializes thinking object for deepseek-v4-flash" (fun () ->
      let config =
        declared_deepseek_config
          ~enable_thinking:true
          ~reasoning_effort:Reasoning_effort.High
          "deepseek-v4-flash"
      in
      let body = build_request ~config ~messages:[] () in
      let json = Yojson.Safe.from_string body in
      let open Yojson.Safe.Util in
      json |> member "thinking" |> member "type" |> to_string = "enabled"
      && json |> member "reasoning_effort" |> to_string = "high")
  ; holds "build_request serializes disabled thinking for deepseek-v4-pro" (fun () ->
      let config = declared_deepseek_config ~enable_thinking:false "deepseek-v4-pro" in
      let body = build_request ~config ~messages:[] () in
      let json = Yojson.Safe.from_string body in
      let open Yojson.Safe.Util in
      json |> member "thinking" |> member "type" |> to_string = "disabled"
      && json |> member "reasoning_effort" = `Null)
  ; holds "reasoning-effort none reaches the wire under the Reasoning_effort dialect" (fun () ->
      let config =
        ollama_cloud_config
          ~capabilities:ollama_cloud_reasoning_effort_capabilities
          ~reasoning_effort:Reasoning_effort.None_
          ()
      in
      let body = build_request ~config ~messages:[] () in
      let json = Yojson.Safe.from_string body in
      let open Yojson.Safe.Util in
      json |> member "reasoning_effort" |> to_string = "none")
  ; holds "No_thinking_control leaves the effort unexpressible, not merely unsent" (fun () ->
      let config =
        ollama_cloud_config
          ~capabilities:ollama_cloud_no_thinking_control_capabilities
          ~reasoning_effort:Reasoning_effort.None_
          ()
      in
      match build_request ~config ~messages:[] () with
      | _ -> false
      | exception Invalid_argument message ->
        (* The declaration, not the endpoint, is what refuses. Declaring
           No_thinking_control for a model whose wire does accept the control
           means the request cannot carry it at all. *)
        let needle = "reasoning_effort is unsupported" in
        let n = String.length needle in
        let rec scan i =
          i + n <= String.length message
          && (String.equal (String.sub message i n) needle || scan (i + 1))
        in
        scan 0)
  ; holds "openai compat does not infer ZAI thinking from bare GLM model or URL" (fun () ->
      let config =
        Provider_config.make
          ~kind:OpenAI_compat
          ~model_id:"glm-5"
          ~base_url:"https://api.z.ai/api/coding/paas/v4"
          ~enable_thinking:true
          ~preserve_thinking:true
          ()
      in
      let body = build_request ~config ~messages:[] () in
      let json = Yojson.Safe.from_string body in
      let open Yojson.Safe.Util in
      json |> member "thinking" = `Null && json |> member "reasoning_effort" = `Null)
  ; holds "openai compat does not infer ZAI preserve control from bare GLM model or URL" (fun () ->
      let config =
        Provider_config.make
          ~kind:OpenAI_compat
          ~model_id:"glm-5"
          ~base_url:"https://api.z.ai/api/coding/paas/v4"
          ~enable_thinking:true
          ~preserve_thinking:true
          ()
      in
      let body = build_request ~config ~messages:[] () in
      let json = Yojson.Safe.from_string body in
      let open Yojson.Safe.Util in
      json |> member "thinking" = `Null)
  ; holds "build_request emits reasoning_effort for Openai reasoning models" (fun () ->
      let capabilities =
        { Capabilities.openai_compat_chat_extended_capabilities with
          accepted_reasoning_efforts = Some [ Reasoning_effort.Low ]
        }
      in
      let config =
        Provider_config.make
          ~kind:OpenAI_compat
          ~model_id:"gpt-5.1"
          ~base_url:"https://api.openai.com/v1"
          ~enable_thinking:true
          ~reasoning_effort:Reasoning_effort.Low
          ~model_capabilities_override:capabilities
          ()
      in
      let body = build_request ~config ~messages:[] () in
      let json = Yojson.Safe.from_string body in
      let open Yojson.Safe.Util in
      json |> member "reasoning_effort" |> to_string = "low"
      && json |> member "thinking" = `Null
      && json |> member "enable_thinking" = `Null)
  ; holds "build_request omits thinking request fields for native Kimi" (fun () ->
      let config =
        Provider_config.make
          ~kind:Kimi
          ~model_id:"kimi-for-coding"
          ~base_url:"https://api.moonshot.ai/v1"
          ~enable_thinking:false
          ()
      in
      let body = build_request ~config ~messages:[] () in
      let json = Yojson.Safe.from_string body in
      let open Yojson.Safe.Util in
      json |> member "thinking" = `Null
      && json |> member "reasoning_effort" = `Null
      && json |> member "chat_template_kwargs" = `Null)
  ; holds "build_request omits thinking params for No_thinking_control" (fun () ->
      (* Generic unknown OpenAI-compatible model ids fall back to
         No_thinking_control and must not emit any provider-specific thinking
         parameter. *)
      let config =
        Provider_config.make
          ~kind:OpenAI_compat
          ~model_id:"llama-3.3-70b"
          ~base_url:"http://localhost"
          ~enable_thinking:true
          ()
      in
      let body = build_request ~config ~messages:[] () in
      let json = Yojson.Safe.from_string body in
      let open Yojson.Safe.Util in
      (* llama-3.3-70b resolves to default_capabilities (No_thinking_control),
         so neither thinking nor chat_template_kwargs should appear *)
      json |> member "thinking" = `Null && json |> member "chat_template_kwargs" = `Null)
  ; holds "max_tokens clamped to capability ceiling when caller exceeds cap" (fun () ->
      (* glm-5 on the glm provider has max_output_tokens = Some 128_000 in
         models.toml. When caller requests 200_000, backend must clamp to 128_000
         to avoid server 400 rejection. Regression guard for S07. *)
      let config =
        Provider_config.make
          ~kind:Provider_config.Glm
          ~model_id:"glm-5"
          ~base_url:"https://api.z.ai/api/paas/v4"
          ~max_tokens:200_000
          ()
      in
      let body = build_request ~config ~messages:[] () in
      let json = Yojson.Safe.from_string body in
      let open Yojson.Safe.Util in
      json |> member "max_tokens" |> to_int = 128_000)
  ; holds "max_tokens passed through when within capability cap" (fun () ->
      let config =
        Provider_config.make
          ~kind:Provider_config.Glm
          ~model_id:"glm-5"
          ~base_url:"https://api.z.ai/api/paas/v4"
          ~max_tokens:2_000
          ()
      in
      let body = build_request ~config ~messages:[] () in
      let json = Yojson.Safe.from_string body in
      let open Yojson.Safe.Util in
      json |> member "max_tokens" |> to_int = 2_000)
  ; holds "max_tokens omitted on caller None even when the catalog declares a cap" (fun () ->
      (* #2517: the catalog cap is a validation ceiling, not a request
         default. glm-5 declares max_output_tokens = Some 128_000, but a
         caller that sends None wants the provider's own default policy — the
         field must be absent from the wire, not populated with the ceiling
         (on GLM the context window bounds input + reasoning + output jointly,
         so ceiling injection can overflow the contract on long prompts). *)
      let config =
        Provider_config.make
          ~kind:Provider_config.Glm
          ~model_id:"glm-5"
          ~base_url:"https://api.z.ai/api/paas/v4"
          ()
      in
      let body = build_request ~config ~messages:[] () in
      let json = Yojson.Safe.from_string body in
      match json with
      | `Assoc fields -> not (List.mem_assoc "max_tokens" fields)
      | _ -> false)
  ; holds "build_request emits chat_template_kwargs for declared nvidia (Chat_template_kwargs)" (fun () ->
      (* The declared endpoint capability resolves to provider_l_capabilities, which has
         thinking_control_format = Chat_template_kwargs. The serializer
         must emit {"chat_template_kwargs": {"enable_thinking": true}}
         when enable_thinking is set. This is the only thinking branch
         that lacked a test — Thinking_object and No_thinking_control
         already have coverage. *)
      let config =
        Provider_config.make
          ~kind:OpenAI_compat
          ~model_id:"nvidia-ultra-253b"
          ~base_url:"https://integrate.api.nvidia.com"
          ~enable_thinking:true
          ~model_capabilities_override:Capabilities.provider_l_capabilities
          ()
      in
      let body = build_request ~config ~messages:[] () in
      let json = Yojson.Safe.from_string body in
      let open Yojson.Safe.Util in
      let ctk = json |> member "chat_template_kwargs" in
      ctk |> member "enable_thinking" |> to_bool = true && json |> member "thinking" = `Null)
  (* llama-server prefill liveness: a binding that declares return-progress asks the
     server to stream prompt_progress chunks during prefill, so the first-event
     and idle deadlines observe liveness instead of prefill silence. The field
     rides only streamed requests — a non-stream request has no chunks to
     carry progress on. *)
  ; holds "build_request emits return_progress only on streamed requests" (fun () ->
      let config =
        Provider_config.make
          ~kind:OpenAI_compat
          ~model_id:"qwen3.8-27b"
          ~base_url:"http://127.0.0.1:9010"
          ~return_progress:true
          ()
      in
      let streamed = build_request ~stream:true ~config ~messages:[] () in
      let plain = build_request ~config ~messages:[] () in
      let open Yojson.Safe.Util in
      Yojson.Safe.from_string streamed |> member "return_progress" = `Bool true
      && Yojson.Safe.from_string plain |> member "return_progress" = `Null)
  ; holds "build_request omits return_progress by default" (fun () ->
      let config =
        Provider_config.make
          ~kind:OpenAI_compat
          ~model_id:"qwen3.8-27b"
          ~base_url:"http://127.0.0.1:9010"
          ()
      in
      let streamed = build_request ~stream:true ~config ~messages:[] () in
      let open Yojson.Safe.Util in
      Yojson.Safe.from_string streamed |> member "return_progress" = `Null)
  ; holds "build_request emits chat_template_kwargs for declared qwen3 endpoint" (fun () ->
      let config =
        Provider_config.make
          ~kind:OpenAI_compat
          ~model_id:"qwen3.5-35b-a3b"
          ~base_url:"http://localhost"
          ~enable_thinking:true
          ~model_capabilities_override:Capabilities.provider_l_capabilities
          ()
      in
      let body = build_request ~config ~messages:[] () in
      let json = Yojson.Safe.from_string body in
      let open Yojson.Safe.Util in
      let ctk = json |> member "chat_template_kwargs" in
      ctk |> member "enable_thinking" |> to_bool = true && json |> member "thinking" = `Null)
  ; holds "build_request emits chat_template_kwargs preserve_thinking for declared qwen3 \
     endpoint" (fun () ->
      let config =
        Provider_config.make
          ~kind:OpenAI_compat
          ~model_id:"qwen3.5-35b-a3b"
          ~base_url:"http://localhost"
          ~enable_thinking:true
          ~preserve_thinking:true
          ~model_capabilities_override:Capabilities.provider_l_capabilities
          ()
      in
      let body = build_request ~config ~messages:[] () in
      let json = Yojson.Safe.from_string body in
      let open Yojson.Safe.Util in
      let ctk = json |> member "chat_template_kwargs" in
      ctk |> member "enable_thinking" |> to_bool = true
      && ctk |> member "preserve_thinking" |> to_bool = true
      && json |> member "thinking" = `Null)
  ; holds "build_request rejects explicit seed when model does not support it" (fun () ->
      let config =
        Provider_config.make
          ~kind:Provider_config.Glm
          ~model_id:"glm-5.1"
          ~base_url:"https://api.z.ai/api/paas/v4"
          ~seed:42
          ()
      in
      match build_request ~config ~messages:[] () with
      | _ -> false
      | exception Invalid_argument message ->
        String.equal
          message
          "Backend_openai_request.build_request: model \"glm-5.1\" does not support seed")
  ; holds "build_request emits only an explicit supported seed" (fun () ->
      let capabilities = { Capabilities.default_capabilities with supports_seed = true } in
      let config =
        Provider_config.make
          ~kind:Provider_config.OpenAI_compat
          ~model_id:"seed-capable-model"
          ~base_url:"http://localhost"
          ~model_capabilities_override:capabilities
          ~seed:42
          ()
      in
      let body = build_request ~config ~messages:[] () in
      Yojson.Safe.Util.(body |> Yojson.Safe.from_string |> member "seed" |> to_int) = 42)
  ]
;;

let suites = [ "backend_openai", rules ]
