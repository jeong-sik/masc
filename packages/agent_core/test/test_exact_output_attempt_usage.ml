open Agent_core_test_deps
open Llm_provider
open Exact_output_attempt_usage

let rules =
  [ holds "a valid answer can have absent, partial, cost-only or explicitly zero counters" (fun () ->
      let read (usage, compatibility, expected) =
        let body = Printf.sprintf
          {|{"id":"c","model":"m","choices":[{"message":{"content":"yes"},"finish_reason":"stop"}],"usage":%s}|} usage in
        match parse ~http_codec:Provider_http_codec.openai_chat ~provider_kind:Provider_config.OpenAI_compat body with
        | Error _ -> false
        | Ok ((answer, report), _) ->
          let tokens = Option.map (fun (u : Types.api_usage) -> u.input_tokens, u.output_tokens) report in
          Option.is_some answer.usage = compatibility && tokens = expected
      in
      List.for_all read
        [ "{}", true, None
        ; {|{"cost":0.03}|}, true, None
        ; {|{"prompt_tokens":5}|}, true, None
        ; {|{"prompt_tokens":-1,"completion_tokens":0}|}, false, None
        ; {|{"prompt_tokens":4,"prompt_tokens":9,"completion_tokens":0}|}, false, None
        ; {|{"prompt_tokens":4,"input_tokens":9,"completion_tokens":0,"cost":0.03}|}, true, None
        ; {|{"prompt_tokens":0,"completion_tokens":0}|}, true, Some (0, 0)
        ])
  ; holds "an Anthropic answer with a negative reported output has no usable visit meter" (fun () ->
      let body =
        {|{"id":"c","model":"m","content":[{"type":"text","text":"ok"}],"stop_reason":"end_turn","usage":{"input_tokens":7,"output_tokens":-1}}|} in
      match parse ~http_codec:Provider_http_codec.anthropic_messages ~provider_kind:Provider_config.Anthropic body with
      | Ok ((answer, None), _) ->
        let reported = Types.reported_tokens answer in
        Option.is_none answer.usage && reported.reported_input_tokens = Some 7
        && reported.reported_output_tokens = None
      | Ok _ | Error _ -> false)
  ; holds "a queued Responses projection retains its observed cost on the refused visit" (fun () ->
      let body =
        {|{"object":"response","id":"resp_1","status":"queued","output":[],"usage":{"input_tokens":3,"output_tokens":1}}|} in
      match parse ~http_codec:Provider_http_codec.openai_responses ~provider_kind:Provider_config.OpenAI_compat body with
      | Error (_, lifecycle, Some usage) ->
        lifecycle = Some (Backend_openai_responses.Observed_status Queued)
        && usage.input_tokens = 3 && usage.output_tokens = 1
      | Error (_, _, None) | Ok _ -> false)
  ]
;;

let suites = [ "exact_output_attempt_usage", rules ]
