open Agent_core_test_deps
open Llm_provider
open Provider_http_codec

let rules =
  [ holds "Gemini reports billed axes independently, including explicit zero" (fun () ->
      let read fields =
        let observed =
          Token_usage.observe gemini_generate_content Token_usage.empty
            (`Assoc [ "usageMetadata", `Assoc fields ])
        in
        let response =
          Token_usage.attach gemini_generate_content observed
            { Types.id = "gem"; model = "fixture"; unreadable_tool_uses = []
            ; stop_reason = Types.EndTurn; content = []
            ; usage = Some { Types.zero_api_usage with input_tokens = 3 }; telemetry = None }
        in
        let counts = Types.reported_tokens response in
        counts.reported_input_tokens, counts.reported_output_tokens
      in
      read [ "toolUsePromptTokenCount", `Int 3; "thoughtsTokenCount", `Int 0 ]
        = (Some 3, Some 0)
      && read [ "promptTokenCount", `Int 3 ] = (Some 3, None)
      && read [ "candidatesTokenCount", `Int 0 ] = (None, Some 0)
      && read [ "candidatesTokenCount", `Int 0; "thoughtsTokenCount", `Int (-1) ]
         = (None, None))
  ; holds "kind owns codec; path and model strings do not infer it" (fun () ->
      let codec ?request_path ~kind ~model_id () =
        Provider_config.make ?request_path ~kind ~model_id ~base_url:"https://example.test" ()
        |> of_config
      in
      let cases =
        [ ( codec ~kind:Provider_config.Anthropic ~model_id:"model" ()
          , anthropic_messages
          , false
          , Raw_schema )
        ; ( codec
              ~request_path:"/v1/chat/completions"
              ~kind:Provider_config.Kimi
              ~model_id:"kimi-for-coding"
              ()
          , anthropic_messages
          , false
          , Raw_schema )
        ; ( codec ~kind:Provider_config.OpenAI_compat ~model_id:"kimi-for-coding" ()
          , openai_chat
          , true
          , Openai_named_schema )
        ; ( codec
              ~request_path:"/v1/responses"
              ~kind:Provider_config.OpenAI_compat
              ~model_id:"model"
              ()
          , openai_responses
          , true
          , Openai_named_schema )
        ; ( codec ~kind:Provider_config.Ollama ~model_id:"model" ()
          , ollama_chat
          , true
          , Raw_schema )
        ; ( codec ~kind:Provider_config.Gemini ~model_id:"model" ()
          , gemini_generate_content
          , true
          , Raw_schema )
        ]
      in
      List.for_all
        (fun (actual, expected, json_mode, schema_wire) ->
           actual = expected
           && Bool.equal (supports_json_mode actual) json_mode
           && json_schema_wire actual = schema_wire)
        cases
      &&
      match codec ~kind:Provider_config.Glm ~model_id:"model" () with
      | Glm_chat as codec ->
        supports_json_mode codec && json_schema_wire codec = Openai_named_schema
      | Anthropic_messages | Openai_chat | Openai_responses | Ollama_chat
      | Gemini_generate_content -> false)
  (* A stream consumer adds up the deltas; the final receipt reads the last
     observation. Both must end at one count, whatever each packet left out. *)
  ; holds "Anthropic partial updates add up to the final count" (fun () ->
      let readings = [ None; Some 0; Some 5; Some (-1) ] in
      let add name value fields =
        match value with
        | None -> fields
        | Some n -> (name, `Int n) :: fields
      in
      let packets =
        List.concat_map
          (fun read ->
             List.concat_map
               (fun total ->
                  List.concat_map
                    (fun short ->
                       List.map
                         (fun long ->
                            let lifetimes =
                              []
                              |> add "ephemeral_1h_input_tokens" long
                              |> add "ephemeral_5m_input_tokens" short
                            in
                            `Assoc
                              [ ( "usage"
                                , `Assoc
                                    ([ "input_tokens", `Int 3; "cache_creation", `Assoc lifetimes ]
                                     |> add "cache_read_input_tokens" read
                                     |> add "cache_creation_input_tokens" total) )
                              ])
                         readings)
                    readings)
               readings)
          readings
      in
      let counts observed =
        let response =
          Token_usage.attach
            anthropic_messages
            observed
            { Types.id = "counted"
            ; model = "fixture"
            ; unreadable_tool_uses = []
            ; stop_reason = Types.EndTurn
            ; content = []
            ; usage = Some Types.zero_api_usage
            ; telemetry = None
            }
        in
        ( Option.map (fun (usage : Types.api_usage) -> usage.input_tokens) response.usage
        , Option.bind response.telemetry (fun telemetry -> telemetry.Types.reported_cache_usage) )
      in
      let overlay original = function
        | None -> original
        | Some _ as value -> value
      in
      let input_only =
        Token_usage.observe
          anthropic_messages
          Token_usage.empty
          (`Assoc [ "usage", `Assoc [ "input_tokens", `Int 3 ] ])
      in
      List.for_all
        (fun packet ->
           let first = Token_usage.observe anthropic_messages Token_usage.empty packet in
           let after_input, _ = Token_usage.anthropic_event input_only packet in
           counts first = counts after_input
           &&
           match counts first with
           | _, None -> false
           | input, Some cache ->
             List.for_all
               (fun next ->
                  let updated, (delta : Types.delta_usage) = Token_usage.anthropic_event first next in
                  let replayed : Types.reported_cache_usage =
                    { cache_creation_input_tokens =
                        overlay cache.cache_creation_input_tokens delta.cache_creation_input_tokens
                    ; cache_read_input_tokens =
                        overlay cache.cache_read_input_tokens delta.cache_read_input_tokens
                    }
                  in
                  let replayed_input =
                    if delta.input_snapshot then delta.input_tokens
                    else overlay input delta.input_tokens
                  in
                  counts updated = (replayed_input, Some replayed))
               packets)
        packets)
  ]
;;

let suites = [ "provider_http_codec", rules ]
