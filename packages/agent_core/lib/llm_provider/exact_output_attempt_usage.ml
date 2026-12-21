(* The answering API permits partially populated usage objects and normalizes
   missing fields. A subtotal needs evidence for both of the counts it adds. *)
let parse ?generation_dispatch ?(http_status = 200) ~http_codec ~provider_kind body =
  let project json response =
    Complete_sync.foreground_response ~http_codec ~http_status
      ~shared:(Option.is_some generation_dispatch) json response,
    Provider_http_codec.Token_usage.subtotal response in
  match Complete_sync.parse_sync_response_projected ?generation_dispatch ~http_status ~http_codec
          ~provider_kind ~project body with
  | Ok ((Ok response, usage), lifecycle) -> Ok ((response, usage), lifecycle)
  | Ok ((Error error, usage), lifecycle) -> Error (error, lifecycle, usage)
  | Error (error, lifecycle) -> Error (error, lifecycle, None)
;;

let%test "a valid answer can have absent, partial, cost-only or explicitly zero counters" =
  let read (usage, expected) =
    let body = Printf.sprintf
      {|{"id":"c","model":"m","choices":[{"message":{"content":"yes"},"finish_reason":"stop"}],"usage":%s}|} usage in
    match parse ~http_codec:Provider_http_codec.openai_chat ~provider_kind:Provider_config.OpenAI_compat body with
    | Error _ -> false
    | Ok ((answer, report), _) ->
      let tokens = Option.map (fun (u : Types.api_usage) -> u.input_tokens, u.output_tokens) report in
      Option.is_some answer.usage && tokens = expected
  in
  List.for_all read
    [ "{}", None
    ; {|{"cost":0.03}|}, None
    ; {|{"prompt_tokens":5}|}, None
    ; {|{"prompt_tokens":-1,"completion_tokens":0}|}, None
    ; {|{"prompt_tokens":4,"prompt_tokens":9,"completion_tokens":0}|}, None
    ; {|{"prompt_tokens":0,"completion_tokens":0}|}, Some (0, 0)
    ]
;;

let%test "an Anthropic answer with a negative reported output has no usable visit meter" =
  let body =
    {|{"id":"c","model":"m","content":[{"type":"text","text":"ok"}],"stop_reason":"end_turn","usage":{"input_tokens":7,"output_tokens":-1}}|} in
  match parse ~http_codec:Provider_http_codec.anthropic_messages ~provider_kind:Provider_config.Anthropic body with
  | Ok (({ usage = Some u; _ }, None), _) -> u.output_tokens = -1
  | Ok _ | Error _ -> false
;;

let%test "a queued Responses projection retains its observed cost on the refused visit" =
  let body =
    {|{"object":"response","id":"resp_1","status":"queued","output":[],"usage":{"input_tokens":3,"output_tokens":1}}|} in
  match parse ~http_codec:Provider_http_codec.openai_responses ~provider_kind:Provider_config.OpenAI_compat body with
  | Error (_, lifecycle, Some usage) ->
    lifecycle = Some (Backend_openai_responses.Observed_status Queued)
    && usage.input_tokens = 3 && usage.output_tokens = 1
  | Error (_, _, None) | Ok _ -> false
;;
