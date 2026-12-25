open Agent_core_test_deps
open Llm_provider
open Types
open Result.Syntax
open Backend_ollama

let parse_response ?content_inline_reasoning body =
  parse_ollama_response_with_json ?content_inline_reasoning body |> Result.map snd
;;

let rules =
  [ holds "build_request omits keep_alive when caller omits it" (fun () ->
      let config =
        Provider_config.make
          ~kind:Ollama
          ~model_id:"qwen3.5:35b-a3b-nvfp4"
          ~base_url:"http://127.0.0.1:11434"
          ()
      in
      let messages =
        [ { origin = Types.Conversation;  role = User
          ; content = [ Text "hi" ]
          ; name = None
          ; tool_call_id = None
          ; metadata = []
          }
        ]
      in
      let body = build_request ~config ~messages () in
      let json = Yojson.Safe.from_string body in
      Yojson.Safe.Util.member "keep_alive" json = `Null)
  ; holds "build_request preserves explicit keep_alive duration" (fun () ->
      let config =
        Provider_config.make
          ~kind:Ollama
          ~model_id:"qwen3.5:35b-a3b-nvfp4"
          ~base_url:"http://127.0.0.1:11434"
          ~keep_alive:"5m"
          ()
      in
      let messages =
        [ { origin = Types.Conversation;  role = User
          ; content = [ Text "hi" ]
          ; name = None
          ; tool_call_id = None
          ; metadata = []
          }
        ]
      in
      let body = build_request ~config ~messages () in
      let json = Yojson.Safe.from_string body in
      let open Yojson.Safe.Util in
      json |> member "keep_alive" |> to_string = "5m")
  ; holds "build_request serializes explicit keep_alive integer as JSON integer" (fun () ->
      let config =
        Provider_config.make
          ~kind:Ollama
          ~model_id:"qwen3.5:35b-a3b-nvfp4"
          ~base_url:"http://127.0.0.1:11434"
          ~keep_alive:"-1"
          ()
      in
      let messages =
        [ { origin = Types.Conversation;  role = User
          ; content = [ Text "hi" ]
          ; name = None
          ; tool_call_id = None
          ; metadata = []
          }
        ]
      in
      let body = build_request ~config ~messages () in
      let json = Yojson.Safe.from_string body in
      let open Yojson.Safe.Util in
      json |> member "keep_alive" |> to_int = -1)
  ; holds "build_request config.num_ctx injected into options" (fun () ->
      let config =
        Provider_config.make
          ~kind:Ollama
          ~model_id:"qwen3:8b"
          ~base_url:"http://127.0.0.1:11434"
          ~num_ctx:8192
          ()
      in
      let messages =
        [ { origin = Types.Conversation;  role = User
          ; content = [ Text "hi" ]
          ; name = None
          ; tool_call_id = None
          ; metadata = []
          }
        ]
      in
      let body = build_request ~config ~messages () in
      let json = Yojson.Safe.from_string body in
      let open Yojson.Safe.Util in
      json |> member "options" |> member "num_ctx" |> to_int = 8192)
  ; holds "build_request carries repeat_penalty and repeat_last_n into options" (fun () ->
      let config =
        Provider_config.make
          ~kind:Ollama
          ~model_id:"deepseek-v4-flash:0731"
          ~base_url:"http://127.0.0.1:11434"
          ~repeat_penalty:1.15
          ~repeat_last_n:1024
          ()
      in
      let messages =
        [ { origin = Types.Conversation;  role = User
          ; content = [ Text "hi" ]
          ; name = None
          ; tool_call_id = None
          ; metadata = []
          }
        ]
      in
      let body = build_request ~config ~messages () in
      let json = Yojson.Safe.from_string body in
      let open Yojson.Safe.Util in
      let options = json |> member "options" in
      Float.equal (options |> member "repeat_penalty" |> to_float) 1.15
      && options |> member "repeat_last_n" |> to_int = 1024)
  ; holds "build_request omits the repetition samplers when unset" (fun () ->
      let config =
        Provider_config.make
          ~kind:Ollama
          ~model_id:"deepseek-v4-flash:0731"
          ~base_url:"http://127.0.0.1:11434"
          ()
      in
      let messages =
        [ { origin = Types.Conversation;  role = User
          ; content = [ Text "hi" ]
          ; name = None
          ; tool_call_id = None
          ; metadata = []
          }
        ]
      in
      let body = build_request ~config ~messages () in
      let json = Yojson.Safe.from_string body in
      let open Yojson.Safe.Util in
      let options = json |> member "options" in
      options |> member "repeat_penalty" = `Null
      && options |> member "repeat_last_n" = `Null)
  ; holds "build_request keeps repeat_last_n = -1 meaning the whole context" (fun () ->
      let config =
        Provider_config.make
          ~kind:Ollama
          ~model_id:"deepseek-v4-flash:0731"
          ~base_url:"http://127.0.0.1:11434"
          ~repeat_last_n:(-1)
          ()
      in
      let messages =
        [ { origin = Types.Conversation;  role = User
          ; content = [ Text "hi" ]
          ; name = None
          ; tool_call_id = None
          ; metadata = []
          }
        ]
      in
      let body = build_request ~config ~messages () in
      let json = Yojson.Safe.from_string body in
      let open Yojson.Safe.Util in
      json |> member "options" |> member "repeat_last_n" |> to_int = -1)
  ; holds "build_request omits num_ctx when None" (fun () ->
      let config =
        Provider_config.make
          ~kind:Ollama
          ~model_id:"qwen3:8b"
          ~base_url:"http://127.0.0.1:11434"
          ()
      in
      let messages =
        [ { origin = Types.Conversation;  role = User
          ; content = [ Text "hi" ]
          ; name = None
          ; tool_call_id = None
          ; metadata = []
          }
        ]
      in
      let body = build_request ~config ~messages () in
      let json = Yojson.Safe.from_string body in
      let open Yojson.Safe.Util in
      json |> member "options" |> member "num_ctx" = `Null)
  ; holds "build_request emits only an explicit supported seed" (fun () ->
      let config =
        Provider_config.make
          ~kind:Ollama
          ~model_id:"qwen3:8b"
          ~base_url:"http://127.0.0.1:11434"
          ~seed:42
          ~model_capabilities_override:
            { Capabilities.default_capabilities with supports_seed = true }
          ()
      in
      let body = build_request ~config ~messages:[] () in
      let json = Yojson.Safe.from_string body in
      let open Yojson.Safe.Util in
      json |> member "options" |> member "seed" |> to_int = 42)
  ; holds "build_request omits seed when caller omits it" (fun () ->
      let config =
        Provider_config.make
          ~kind:Ollama
          ~model_id:"qwen3:8b"
          ~base_url:"http://127.0.0.1:11434"
          ()
      in
      let body = build_request ~config ~messages:[] () in
      let json = Yojson.Safe.from_string body in
      Yojson.Safe.Util.(json |> member "options" |> member "seed") = `Null)
  ; holds "build_request rejects non-positive explicit num_ctx" (fun () ->
      let config =
        Provider_config.make
          ~kind:Ollama
          ~model_id:"qwen3:8b"
          ~base_url:"http://127.0.0.1:11434"
          ~num_ctx:0
          ()
      in
      match build_request ~config ~messages:[] () with
      | _ -> false
      | exception Invalid_argument message ->
        String.equal message "Backend_ollama.build_request: num_ctx must be positive, got 0")
  ; holds "a sync response: populates timings from eval_count/eval_duration" (fun () ->
      let json =
        {|{"model":"qwen3.5:35b-a3b-nvfp4","done":true,"done_reason":"stop",
       "message":{"role":"assistant","content":"hi"},
       "prompt_eval_count":100,"prompt_eval_duration":200000000,
       "eval_count":120,"eval_duration":2000000000}|}
      in
      match parse_response json with
      | Error _ -> false
      | Ok resp ->
        (match resp.telemetry with
         | Some { timings = Some t; _ } ->
           t.predicted_n = Some 120
           && (match t.predicted_per_second with
               | Some v -> abs_float (v -. 60.0) < 0.001
               | None -> false)
           && t.prompt_n = Some 100
           &&
             (match t.prompt_per_second with
             | Some v -> abs_float (v -. 500.0) < 0.001
             | None -> false)
         | _ -> false))
  ; holds "a sync response: maps prompt/eval counts to usage" (fun () ->
      let json =
        {|{"model":"qwen3.5:35b-a3b-nvfp4","done":true,"done_reason":"stop",
       "message":{"role":"assistant","content":"hi"},
       "prompt_eval_count":17,"eval_count":23}|}
      in
      match parse_response json with
      | Error _ -> false
      | Ok resp ->
        (match resp.usage with
         | Some usage ->
           usage.input_tokens = 17
           && usage.output_tokens = 23
           && usage.cache_creation_input_tokens = 0
           && usage.cache_read_input_tokens = 0
         | None -> false))
  ; holds "a sync response: guards zero eval_duration" (fun () ->
      let json =
        {|{"model":"qwen3.5:35b-a3b-nvfp4","done":true,"done_reason":"stop",
       "message":{"role":"assistant","content":"hi"},
       "eval_count":10,"eval_duration":0}|}
      in
      match parse_response json with
      | Error _ -> false
      | Ok resp ->
        (match resp.telemetry with
         | Some { timings = Some t; _ } ->
           (* eval_count present → timings record exists,
              but predicted_per_second is None because duration is 0. *)
           t.predicted_n = Some 10 && t.predicted_per_second = None
         | _ -> false))
  ; holds "a sync response: returns timings=None when no timing fields present" (fun () ->
      let json =
        {|{"model":"qwen3.5:35b-a3b-nvfp4","done":true,"done_reason":"stop",
       "message":{"role":"assistant","content":"hi"}}|}
      in
      match parse_response json with
      | Error _ -> false
      | Ok resp ->
        (match resp.telemetry with
         | Some { timings = None; _ } -> true
         | _ -> false))
  ; holds "build_request sets think=true when enable_thinking=true" (fun () ->
      let config =
        Provider_config.make
          ~kind:Ollama
          ~model_id:"qwen3:8b"
          ~base_url:"http://127.0.0.1:11434"
          ~enable_thinking:true
          ()
      in
      let body = build_request ~config ~messages:[] () in
      let json = Yojson.Safe.from_string body in
      let open Yojson.Safe.Util in
      json |> member "think" |> to_bool = true)
  ; holds "build_request sets think=false when enable_thinking=false" (fun () ->
      let config =
        Provider_config.make
          ~kind:Ollama
          ~model_id:"qwen3:8b"
          ~base_url:"http://127.0.0.1:11434"
          ~enable_thinking:false
          ()
      in
      let body = build_request ~config ~messages:[] () in
      let json = Yojson.Safe.from_string body in
      let open Yojson.Safe.Util in
      json |> member "think" |> to_bool = false)
  ; holds "build_request omits think when caller omits it" (fun () ->
      let config =
        Provider_config.make
          ~kind:Ollama
          ~model_id:"qwen3:8b"
          ~base_url:"http://127.0.0.1:11434"
          ()
      in
      let body = build_request ~config ~messages:[] () in
      let json = Yojson.Safe.from_string body in
      Yojson.Safe.Util.member "think" json = `Null)
  ; holds "build_request maps max_tokens to num_predict in options" (fun () ->
      let config =
        Provider_config.make
          ~kind:Ollama
          ~model_id:"qwen3:8b"
          ~base_url:"http://127.0.0.1:11434"
          ~max_tokens:2048
          ()
      in
      let body = build_request ~config ~messages:[] () in
      let json = Yojson.Safe.from_string body in
      let open Yojson.Safe.Util in
      json |> member "options" |> member "num_predict" |> to_int = 2048)
  ; holds "build_request includes top_k in options when supports_top_k=true (default ollama \
     caps)" (fun () ->
      (* Pins the supported path: default Ollama capabilities have
         supports_top_k=true, so the serializer threads top_k into options.
         The capability-gated drop path (supports_top_k=false ->
         warn_capability_drop) is covered by the OpenAI-compat tests in
         backend_openai.ml; Ollama uses the same gate via shared helpers. *)
      let config =
        Provider_config.make
          ~kind:Ollama
          ~model_id:"qwen3:8b"
          ~base_url:"http://127.0.0.1:11434"
          ~top_k:40
          ()
      in
      let body = build_request ~config ~messages:[] () in
      let json = Yojson.Safe.from_string body in
      let open Yojson.Safe.Util in
      json |> member "options" |> member "top_k" |> to_int = 40)
  ; holds "a sync response: maps done_reason=tool_calls to StopToolUse" (fun () ->
      let json =
        {|{"model":"qwen3:8b","done":true,"done_reason":"tool_calls",
       "message":{"role":"assistant","content":"",
         "tool_calls":[{"function":{"name":"get_weather","arguments":"{\"city\":\"Seoul\"}"}}]}}|}
      in
      match parse_response json with
      | Error _ -> false
      | Ok resp ->
        resp.stop_reason = Types.StopToolUse
        &&
          (match resp.content with
          | [ Types.ToolUse { name = "get_weather"; _ } ] -> true
          | []
          | [ Types.ToolUse _ ]
          | [ ( Types.Text _
              | Types.Thinking _
              | Types.ReasoningDetails _
              | Types.RedactedThinking _
              | Types.ToolReference _ | Types.ToolResult _
              | Types.Image _
              | Types.Document _
              | Types.Audio _ )
            ]
          | _ :: _ :: _ -> false))
  ; holds "a sync response: rejects tool_calls without tool blocks" (fun () ->
      match
        parse_response
          {|{"model":"qwen3:8b","done":true,"done_reason":"tool_calls","message":{"role":"assistant","content":""}}|}
      with
      | Ok response -> response.stop_reason = Types.UnmatchedToolCalls
      | Error _ -> false)
  ; holds "a sync response: trusts complete tool blocks over stop label" (fun () ->
      let json =
        {|{"model":"qwen3:8b","done":true,"done_reason":"stop",
       "message":{"role":"assistant","content":"",
         "tool_calls":[{"function":{"name":"get_weather","arguments":"{\"city\":\"Seoul\"}"}}]}}|}
      in
      match parse_response json with
      | Ok response -> response.stop_reason = Types.StopToolUse
      | Error _ -> false)
  ; holds "a sync response: keeps unknown reason non-executable" (fun () ->
      let json =
        {|{"model":"qwen3:8b","done":true,"done_reason":"provider_terminal",
       "message":{"role":"assistant","content":"",
         "tool_calls":[{"function":{"name":"get_weather","arguments":"{\"city\":\"Seoul\"}"}}]}}|}
      in
      match parse_response json with
      | Ok response -> response.stop_reason = Types.Unknown "provider_terminal"
      | Error _ -> false)
  ; holds "a sync response: maps overflow done_reason to ContextWindowExceeded" (fun () ->
      match
        parse_response
          {|{"model":"qwen3:8b","done":true,"done_reason":"model_context_window_exceeded","message":{"role":"assistant","content":""}}|}
      with
      | Ok response -> response.stop_reason = Types.ContextWindowExceeded
      | Error _ -> false)
  ; holds "a sync response: returns Error on error field" (fun () ->
      let json = {|{"error":"model \"nonexistent\" not found, try pulling it first"}|} in
      match parse_response json with
      | Error error -> String.equal (response_error_message error) {|model "nonexistent" not found, try pulling it first|}
      | Ok _ -> false)
  ; holds "a sync response: rejects a missing message" (fun () ->
      match parse_response {|{"model":"qwen3:8b","done":true}|} with
      | Error (Malformed_response "malformed_ollama_response:missing_message") -> true
      | Error _ | Ok _ -> false)
  ; holds "a sync response: rejects a missing done reason" (fun () ->
      match
        parse_response
          {|{"model":"qwen3:8b","done":true,"message":{"role":"assistant","content":"ok"}}|}
      with
      | Error (Malformed_response "malformed_ollama_response:missing_done_reason") -> true
      | Error _ | Ok _ -> false)
  ; holds "a sync response: rejects a non-object message" (fun () ->
      match parse_response {|{"done":true,"message":"not-an-object"}|} with
      | Error (Malformed_response "malformed_ollama_response:message_not_object") -> true
      | Error _ | Ok _ -> false)
  ; holds "a sync response: rejects malformed message content" (fun () ->
      match parse_response {|{"done":true,"message":{"content":["not","text"]}}|} with
      | Error (Malformed_response "malformed_ollama_message:content_not_string") -> true
      | Error _ | Ok _ -> false)
  ; holds "a sync response: extracts thinking block from message" (fun () ->
      let json =
        {|{"model":"qwen3:8b","done":true,"done_reason":"stop",
       "message":{"role":"assistant","content":"The answer is 42.",
         "thinking":"Let me reason about this step by step."}}|}
      in
      match parse_response json with
      | Error _ -> false
      | Ok resp ->
        (match resp.content with
         | [ Types.Thinking { content = thinking }; Types.Text "The answer is 42." ] ->
           String.length thinking > 0
         | []
         | [ ( Types.Text _
             | Types.Thinking _
             | Types.ReasoningDetails _
             | Types.RedactedThinking _
             | Types.ToolUse _
             | Types.ToolReference _ | Types.ToolResult _
             | Types.Image _
             | Types.Document _
             | Types.Audio _ )
           ]
         | [ _; _ ]
         | _ :: _ :: _ :: _ -> false))
  ; holds "Ollama sync keeps ordered inline channels only under declared framing" (fun () ->
      let wire = {|{"model":"fixture","done":true,"done_reason":"stop","message":{"content":"A<think>B</think>C"}}|} in
      match parse_response ~content_inline_reasoning:Capabilities.Think_tags wire,
            parse_response wire with
      | Ok split, Ok plain ->
          split.content = [Text "A"; Thinking {content="B";signature=None}; Text "C"]
          && plain.content = [Text "A<think>B</think>C"]
      | Ok _, Error _ | Error _, (Ok _ | Error _) -> false)
  ; holds "Ollama sync flush retains unfinished reasoning as reasoning" (fun () ->
      let wire = {|{"model":"fixture","done":true,"done_reason":"stop","message":{"content":"<think>private</thi"}}|} in
      match parse_response ~content_inline_reasoning:Capabilities.Think_tags wire with
      | Ok response ->
          let thinking_text = function
            | Thinking {content;_} -> Some content
            | Text _ | ReasoningDetails _ | RedactedThinking _ | ToolUse _ | ToolReference _ | ToolResult _
            | Image _ | Document _ | Audio _ -> None in
          let blocks = List.map thinking_text response.content in
          List.for_all Option.is_some blocks
          && String.concat "" (List.filter_map Fun.id blocks) = "private</thi"
      | Error _ -> false)
  ]
;;

let suites = [ "backend_ollama", rules ]
