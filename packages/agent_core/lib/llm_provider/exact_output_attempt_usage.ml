(* The answering API permits partially populated usage objects and normalizes
   missing fields. A subtotal needs evidence for both of the counts it adds. *)
let member key = function
  | `Assoc fields ->
    (match List.filter (fun (name, _) -> String.equal name key) fields with
     | [ _, value ] -> Some value
     | [] | _ :: _ :: _ -> None)
  | _ -> None
;;

let counter fields names =
  let rec read reported = function
    | [] -> reported
    | name :: rest ->
      (match List.filter (fun (key, _) -> String.equal key name) fields with
       | [] -> read reported rest
       | [ _, `Int value ] when value >= 0 ->
         (match reported with
          | Some other when other <> value -> None
          | None | Some _ -> read (Some value) rest)
       | _ -> None)
  in
  read None names
;;

let pair object_ input output =
  match object_ with
  | Some (`Assoc fields) ->
    Option.bind (counter fields input) (fun input ->
        Option.map (fun output -> input, output) (counter fields output))
  | _ -> None
;;

let of_response codec json (response : Types.api_response) =
  let counts = match codec with
    | Provider_http_codec.Openai_chat | Glm_chat ->
      let envelope = match json with `List (first :: _) -> first | _ -> json in
      pair (member "usage" envelope)
        [ "prompt_tokens"; "input_tokens" ] [ "completion_tokens"; "output_tokens" ]
    | Anthropic_messages | Openai_responses ->
      pair (member "usage" json) [ "input_tokens" ] [ "output_tokens" ]
    | Gemini_generate_content ->
      pair (member "usageMetadata" json) [ "promptTokenCount" ] [ "candidatesTokenCount" ]
    | Ollama_chat ->
      pair (Some json) [ "prompt_eval_count" ] [ "eval_count" ]
  in
  match counts, response.usage with
  | Some _, Some usage
    when usage.input_tokens >= 0 && usage.output_tokens >= 0
         && usage.cache_creation_input_tokens >= 0 && usage.cache_read_input_tokens >= 0
         && Option.fold ~none:true ~some:(fun cost -> Float.is_finite cost && cost >= 0.) usage.cost_usd ->
    Some usage
  | Some (0, 0), None when codec = Provider_http_codec.ollama_chat ->
    (* This codec omits an all-zero answer usage even when both fields arrived. *)
    Some Types.zero_api_usage
  | _ -> None
;;

let parse ?generation_dispatch ?(http_status = 200) ~http_codec ~provider_kind body =
  let project json response =
    Complete_sync.foreground_response ~http_codec ~http_status
      ~shared:(Option.is_some generation_dispatch) json response,
    of_response http_codec json response in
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
