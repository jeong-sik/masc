open Agent_core_test_deps
open Llm_provider
open Types
open Backend_glm

let rules =
  [ holds "glm quota envelopes promote to hard quota" (fun () ->
      List.for_all
        (fun code ->
          match
            check_glm_error
              (Printf.sprintf {|{"error":{"code":"%s","message":"quota"}}|} code)
          with
          | Some error ->
            (match provider_failure_of_glm_error ~retry_after:None error with
             | Some
                 (Http_error.ProviderFailure
                    { kind = Http_error.Hard_quota { retry_after = None }; _ }) -> true
             | Some (Http_error.HttpError _) | None | Some (Http_error.NetworkError _ | Http_error.Connect_failed _)
             | Some (Http_error.TimeoutError _) | Some (Http_error.AcceptRejected _)
             | Some (Http_error.ProviderTerminal _)
             | Some
                 (Http_error.ProviderFailure
                    { kind =
                        ( Http_error.Hard_quota { retry_after = Some _ }
                        | Http_error.Capacity_exhausted _
                        | Http_error.Capability_mismatch _
                        | Http_error.Cli_policy_invalid _
                        | Http_error.Cli_startup_failed _
                        | Http_error.Provider_parse_error _
                        | Http_error.Provider_wire_error _
                        | Http_error.Provider_reported_error _
                        | Http_error.Provider_interrupted
                        | Http_error.Response_body_too_large _
                        | Http_error.Empty_completion _
                        | Http_error.Context_overflow _
                        | Http_error.Unknown_provider_failure _ )
                    ; _
                    }) -> false)
          | None -> false)
        [ "1113"; "1308"; "1309"; "1310"; "1311"; "1313"; "1314"; "1316"; "1317"
        ; "1318"; "1319"; "1320"; "1321" ])
  ; holds "glm rate limit keeps the http path" (fun () ->
      match check_glm_error {|{"error":{"code":"1305","message":"busy"}}|} with
      | Some error -> Option.is_none (provider_failure_of_glm_error ~retry_after:None error)
      | None -> false)
  ; holds "build_request without thinking is passthrough" (fun () ->
      let config =
        Provider_config.make
          ~kind:Glm
          ~model_id:"glm-5"
          ~base_url:"https://open.bigmodel.cn/api/paas/v4"
          ()
      in
      let messages =
        [ { origin = Types.Conversation;  role = User
          ; content = [ Text "hello" ]
          ; name = None
          ; tool_call_id = None
          ; metadata = []
          }
        ]
      in
      let body = build_request ~config ~messages () in
      let json = Yojson.Safe.from_string body in
      let open Yojson.Safe.Util in
      json |> member "thinking" = `Null)
  ; holds "build_request with thinking injects correct format" (fun () ->
      let config =
        Provider_config.make
          ~kind:Glm
          ~model_id:"glm-5"
          ~base_url:"https://open.bigmodel.cn/api/paas/v4"
          ~enable_thinking:true
          ()
      in
      let messages =
        [ { origin = Types.Conversation;  role = User
          ; content = [ Text "reason" ]
          ; name = None
          ; tool_call_id = None
          ; metadata = []
          }
        ]
      in
      let body = build_request ~config ~messages () in
      let json = Yojson.Safe.from_string body in
      let open Yojson.Safe.Util in
      let thinking = json |> member "thinking" in
      thinking |> member "type" |> to_string = "enabled"
      && thinking |> member "clear_thinking" = `Null)
  ; holds "build_request maps preserve_thinking to GLM clear_thinking=false" (fun () ->
      let config =
        Provider_config.make
          ~kind:Glm
          ~model_id:"glm-5"
          ~base_url:"https://api.z.ai/api/coding/paas/v4"
          ~enable_thinking:true
          ~preserve_thinking:true
          ()
      in
      let messages =
        [ { origin = Types.Conversation;  role = User
          ; content = [ Text "reason" ]
          ; name = None
          ; tool_call_id = None
          ; metadata = []
          }
        ]
      in
      let body = build_request ~config ~messages () in
      let json = Yojson.Safe.from_string body in
      let open Yojson.Safe.Util in
      json |> member "thinking" |> member "clear_thinking" |> to_bool = false)
  ; holds "build_request replays reasoning via typed dialect, not serialize-time branch \
     (Agent Core contract S3.1)" (fun () ->
      (* The reasoning-replay decision flows from the typed
         [Reasoning_dialect.replay_policy] resolved once in [for_provider_config],
         where the branch predicate is the declared
         [preserve_thinking_control_format], not a provider identity or a
         serialize-time branch in the request builder. A config that declares
         [preserve_thinking = true], and one that declares nothing, must echo a
         prior assistant [Thinking] block back as [reasoning_content] unchanged;
         only a declared [preserve_thinking = false] drops it.
         Reverting the dialect resolution leaves the GLM dialect at the dead
         [No_replay] default and turns the [preserved] case red. *)
      let preserved =
        Provider_config.make
          ~kind:Glm
          ~model_id:"glm-5"
          ~base_url:"https://api.z.ai/api/coding/paas/v4"
          ~enable_thinking:true
          ~preserve_thinking:true
          ()
      in
      let default_config =
        Provider_config.make
          ~kind:Glm
          ~model_id:"glm-5"
          ~base_url:"https://api.z.ai/api/coding/paas/v4"
          ()
      in
      let clearing =
        Provider_config.make
          ~kind:Glm
          ~model_id:"glm-5"
          ~base_url:"https://api.z.ai/api/coding/paas/v4"
          ~preserve_thinking:false
          ()
      in
      (* Provenance stamp mirroring the production response path; the projection
         drops unstamped reasoning fail-closed (missing_source) before the replay
         policy is consulted. The source identity is request-knob independent, so
         one stamp is valid for both configs. *)
      let metadata =
        match Reasoning_dialect.reasoning_source_for_provider_config preserved with
        | Ok source -> Reasoning_source.metadata source
        | Error detail -> failwith detail
      in
      let messages =
        [ { origin = Types.Conversation;  role = Assistant
          ; content =
              [ Thinking { content = "prior reasoning"; signature = None }; Text "answer" ]
          ; name = None
          ; tool_call_id = None
          ; metadata
          }
        ]
      in
      let replays config =
        let body = build_request ~config ~messages () in
        let open Yojson.Safe.Util in
        Yojson.Safe.from_string body
        |> member "messages"
        |> to_list
        |> List.exists (fun m ->
          m |> member "reasoning_content" |> to_string_option = Some "prior reasoning")
      in
      replays preserved && replays default_config && not (replays clearing))
  ; holds "build_request preserves ZAI GLM OpenAI-compatible replay and tool content shape" (fun () ->
      let config =
        Provider_config.make
          ~kind:Glm
          ~model_id:"glm-5-turbo"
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
              [ Thinking { content = "prior reasoning"; signature = None }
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
      && assistant |> member "reasoning_content" |> to_string = "prior reasoning"
      && assistant |> member "tool_calls" |> to_list <> [])
  ; holds "build_request emits exactly one thinking key for ZAI GLM (Agent Core contract)" (fun () ->
      (* Regression guard for the duplicate-[thinking]-key bug: GLM thinking now
         comes from the shared OpenAI-compatible request builder. Backend_glm must
         not add a second key. Yojson [member] is blind to duplicates, so count the
         keys directly on the assoc list. *)
      let config =
        Provider_config.make
          ~kind:Glm
          ~model_id:"glm-5"
          ~base_url:"https://api.z.ai/api/coding/paas/v4"
          ~enable_thinking:true
          ()
      in
      let messages =
        [ { origin = Types.Conversation;  role = User
          ; content = [ Text "reason" ]
          ; name = None
          ; tool_call_id = None
          ; metadata = []
          }
        ]
      in
      let body = build_request ~config ~messages () in
      match Yojson.Safe.from_string body with
      | `Assoc fields -> List.length (List.filter (fun (k, _) -> k = "thinking") fields) = 1
      | `List _ | `String _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null -> false)
  ; holds "build_request with declared thinking=false injects disabled" (fun () ->
      let config =
        Provider_config.make
          ~kind:Glm
          ~provider_id:"glm"
          ~model_id:"glm-5.1"
          ~base_url:"https://api.z.ai/api/paas/v4"
          ~enable_thinking:false
          ()
      in
      let messages =
        [ { origin = Types.Conversation;  role = User
          ; content = [ Text "no think" ]
          ; name = None
          ; tool_call_id = None
          ; metadata = []
          }
        ]
      in
      let body = build_request ~config ~messages () in
      let json = Yojson.Safe.from_string body in
      let open Yojson.Safe.Util in
      let thinking = json |> member "thinking" in
      thinking |> member "type" |> to_string = "disabled"
      && json |> member "chat_template_kwargs" = `Null)
  ; holds "check_glm_error detects string code" (fun () ->
      let body = {|{"error":{"code":"1305","message":"service overloaded"}}|} in
      match check_glm_error body with
      | Some err -> err.code = Some "1305" && err.error_class = Some Glm_rate_limited
      | None -> false)
  ; holds "check_glm_error returns None for valid response" (fun () ->
      let body = {|{"choices":[{"message":{"content":"hi"}}]}|} in
      check_glm_error body = None)
  ; holds "check_glm_error handles int code" (fun () ->
      let body = {|{"error":{"code":400,"message":"bad request"}}|} in
      match check_glm_error body with
      | Some err -> err.code = Some "400" && err.error_class = None
      | None -> false)
  ; holds "unknown code is not classified from message prose" (fun () ->
      classify_glm_error ~code:"unknown" = None)
  ; holds "classify quota from code 1113 (arrears)" (fun () ->
      classify_glm_error ~code:"1113" = Some Glm_quota_exceeded)
  ; holds "classify auth from code 1001" (fun () ->
      classify_glm_error ~code:"1001" = Some Glm_auth_error)
  ; holds "code 1304, absent from both code tables, names no quota" (fun () ->
      classify_glm_error ~code:"1304" = None)
  ; holds "classify quota from code 1308 (usage limit)" (fun () ->
      classify_glm_error ~code:"1308" = Some Glm_quota_exceeded)
  ; holds "classify rate limited from code 1305" (fun () ->
      classify_glm_error ~code:"1305" = Some Glm_rate_limited)
  ; holds "classify invalid request from code 1301 (unsafe content)" (fun () ->
      classify_glm_error ~code:"1301" = Some Glm_invalid_request)
  ; holds "http_code quota maps to 429" (fun () ->
      http_code_of_glm_error_class Glm_quota_exceeded = 429)
  ; holds "http_code auth maps to 401" (fun () ->
      http_code_of_glm_error_class Glm_auth_error = 401)
  ; holds "build_request strips chat_template_kwargs from Glm body" (fun () ->
      let config =
        Provider_config.make
          ~kind:Glm
          ~model_id:"glm-5.1"
          ~base_url:"https://api.z.ai/api/coding/paas/v4"
          ~enable_thinking:true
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
      json |> member "chat_template_kwargs" = `Null
      && json |> member "thinking" |> member "type" |> to_string = "enabled")
  ; holds "build_request adds tool_stream when enabled" (fun () ->
      let config =
        Provider_config.make
          ~kind:Glm
          ~model_id:"glm-5.1"
          ~base_url:"https://api.z.ai/api/paas/v4"
          ~tool_stream:true
          ()
      in
      let messages =
        [ { origin = Types.Conversation;  role = User
          ; content = [ Text "weather" ]
          ; name = None
          ; tool_call_id = None
          ; metadata = []
          }
        ]
      in
      let body =
        build_request
          ~stream:true
          ~config
          ~messages
          ~tools:
            [ `Assoc
                [ "name", `String "weather"
                ; "description", `String "Get weather"
                ; "input_schema", `Assoc [ "type", `String "object" ]
                ]
            ]
          ()
      in
      let json = Yojson.Safe.from_string body in
      let open Yojson.Safe.Util in
      json |> member "tool_stream" |> to_bool)
  ; holds "build_request defaults tool_stream on for streaming + tools (Agent Core contract)" (fun () ->
      (* GLM streams tool-call args incrementally only when both [stream] and
         [tool_stream] are set, but [config.tool_stream] defaults false. A
         streaming request carrying tools now defaults [tool_stream] on so the
         args arrive incrementally instead of buffered. *)
      let config =
        Provider_config.make
          ~kind:Glm
          ~model_id:"glm-5.1"
          ~base_url:"https://api.z.ai/api/paas/v4"
          ()
      in
      let () = assert (not config.tool_stream) in
      let messages =
        [ { origin = Types.Conversation;  role = User
          ; content = [ Text "weather" ]
          ; name = None
          ; tool_call_id = None
          ; metadata = []
          }
        ]
      in
      let body =
        build_request
          ~stream:true
          ~config
          ~messages
          ~tools:
            [ `Assoc
                [ "name", `String "weather"
                ; "description", `String "Get weather"
                ; "input_schema", `Assoc [ "type", `String "object" ]
                ]
            ]
          ()
      in
      let json = Yojson.Safe.from_string body in
      let open Yojson.Safe.Util in
      json |> member "tool_stream" |> to_bool)
  ; holds "reasoning_content becomes a leading thinking block" (fun () ->
      let content message =
        match
          parse_response_result
            (Printf.sprintf
               {|{"id":"x","model":"glm-4.7","choices":[{"index":0,"message":%s,"finish_reason":"stop"}]}|}
               message)
        with
        | Ok response -> response.content
        | Error _ -> []
      in
      let answer = [ Text "answer" ] in
      (match
         content {|{"role":"assistant","content":"answer","reasoning_content":"step by step"}|}
       with
       | Thinking { content = "step by step"; _ } :: rest -> rest = answer
       | [] | _ :: _ -> false)
      && content {|{"role":"assistant","content":"answer"}|} = answer
      && content {|{"role":"assistant","content":"answer","reasoning_content":"   "}|} = answer)
  ]
;;

let suites = [ "backend_glm", rules ]
