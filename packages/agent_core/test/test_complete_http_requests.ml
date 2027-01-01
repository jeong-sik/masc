open Alcotest
open Llm_provider
open Test_complete_http_fixture

let anthropic_empty_response stop_reason =
  Printf.sprintf
    {|{"id":"msg-empty","type":"message","role":"assistant","model":"mock","content":[],"stop_reason":"%s","usage":{"input_tokens":10,"output_tokens":0}}|}
    stop_reason
;;

let openai_response text =
  Printf.sprintf
    {|{"id":"chatcmpl-1","object":"chat.completion","model":"gpt-4","choices":[{"index":0,"message":{"role":"assistant","content":"%s"},"finish_reason":"stop"}],"usage":{"prompt_tokens":10,"completion_tokens":5}}|}
    text
;;

let openai_mlx_vlm_response text =
  Printf.sprintf
    {|{"id":"chatcmpl-mlx-1","object":"chat.completion","model":"gpt-4","choices":[{"index":0,"message":{"role":"assistant","content":"%s"},"finish_reason":"stop"}],"usage":{"input_tokens":11,"output_tokens":5,"prompt_tps":21.55,"generation_tps":81.56},"peak_memory":52.66}|}
    text
;;

let openai_responses_tool_call_response () =
  {|{"id":"resp-1","model":"gpt-5.5","status":"completed","output":[
      {"id":"rs-1","type":"reasoning","summary":[{"type":"summary_text","text":"Need a lookup."}]},
      {"id":"fc-1","type":"function_call","call_id":"call_lookup","name":"lookup","arguments":"{\"q\":\"weather\"}"}
    ],
    "usage":{"input_tokens":12,"output_tokens":8,"output_tokens_details":{"reasoning_tokens":3}}}|}
;;

let start_header_capture_server ~sw ~net ~seen response_body =
  let port = fresh_port () in
  let handler _conn req body =
    let _ = Eio.Buf_read.(of_flow ~max_size:max_int body |> take_all) in
    let headers = Cohttp.Request.headers req in
    seen
    := Some
         ( Cohttp.Header.get headers "traceparent"
         , Cohttp.Header.get headers "tracestate"
         , Cohttp.Header.get headers "x-custom" );
    Cohttp_eio.Server.respond_string ~status:`OK ~body:response_body ()
  in
  let socket =
    Eio.Net.listen
      net
      ~sw
      ~backlog:8
      ~reuse_addr:true
      (`Tcp (Eio.Net.Ipaddr.V4.loopback, port))
  in
  let server = Cohttp_eio.Server.make ~callback:handler () in
  Eio.Fiber.fork ~sw (fun () ->
    Cohttp_eio.Server.run socket server ~on_error:(fun _ -> ()));
  Printf.sprintf "http://127.0.0.1:%d" port
;;

(* ── complete: success ───────────────────────────────── *)

let test_complete_anthropic_ok () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let url = start_mock_server ~sw ~net:env#net (anthropic_response "mock response") in
    let config = make_config url in
    match (Complete.complete ~net:env#net ~config ~messages ()).Llm_provider.Completion_outcome.result with
    | Ok resp ->
      check string "model" "mock" resp.model;
      let text =
        List.filter_map
          (function
            | Llm_provider.Types.Text s -> Some s
            | _ -> None)
          resp.content
        |> String.concat ""
      in
      check string "text" "mock response" text;
      Eio.Switch.fail sw Exit
    | Error _ -> fail "expected Ok"
  with
  | Exit -> ()
;;

let test_complete_http_rejects_typed_empty_completion () =
  let run expected wire_stop_reason =
    Eio_main.run
    @@ fun env ->
    try
      Eio.Switch.run
      @@ fun sw ->
      let url =
        start_mock_server ~sw ~net:env#net (anthropic_empty_response wire_stop_reason)
      in
      (Complete.complete ~net:env#net ~config:(make_config url) ~messages ()).Llm_provider.Completion_outcome.result
      |> check_typed_empty_completion expected;
      Eio.Switch.fail sw Exit
    with
    | Exit -> ()
  in
  List.iter
    (fun (expected, wire) -> run expected wire)
    [ Types.EndTurn, "end_turn"
    ; Types.ContextWindowExceeded, "model_context_window_exceeded"
    ; Types.Unknown "new_provider_finish", "new_provider_finish"
    ; Types.UnmatchedToolCalls, "unmatched_tool_calls" ]
;;

let test_complete_http_preserves_content_free_terminal () =
  List.iter (fun (expected, wire_stop_reason) ->
    Eio_main.run @@ fun env ->
    try Eio.Switch.run @@ fun sw ->
      let url = start_mock_server ~sw ~net:env#net
          (anthropic_empty_response wire_stop_reason) in
      (Complete.complete ~net:env#net ~config:(make_config url) ~messages ()).Llm_provider.Completion_outcome.result
      |> check_content_free_terminal expected;
      Eio.Switch.fail sw Exit
    with Exit -> ())
    [ Types.Refusal, "refusal"; Types.MaxTokens, "max_tokens"
    ; Types.ContentFilter, "content_filter"
    ; Types.RepetitionTruncation, "repetition_truncation" ]
;;

let test_complete_request_wire_observer_sees_exact_sync_body () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let captured_body = ref None in
    let observed = ref [] in
    let http_events = ref [] in
    let http_observer = Http_request_observer.create (fun event -> http_events := event :: !http_events; Ok ()) in
    let base_url =
      start_mock_server
        ~sw
        ~net:env#net
        ~capture_body:captured_body
        (openai_response "observed")
    in
    let request_wire_observer observation =
      observed := observation :: !observed;
      Ok ()
    in
    (match
       Http_request_observer.with_observer http_observer (fun () -> (Complete.complete
         ~net:env#net
         ~capture_id:"sync-request-1"
         ~request_wire_observer
         ~config:(make_openai_config base_url)
         ~messages
         ()).Llm_provider.Completion_outcome.result)
     with
     | Error _ -> fail "request observation changed the provider result"
     | Ok _ -> ());
    (match !captured_body, !observed with
     | Some body, [ observation ] ->
       check_observed_request_metadata ~body http_events;
       check
         (option string)
         "capture id"
         (Some "sync-request-1")
         observation.Request_wire_observer.capture_id;
       check string "provider" "openai_compat" observation.provider;
       check string "model" "gpt-4" observation.model;
       check string "codec" "openai-chat" observation.http_codec;
       check bool "sync" false observation.stream;
       check int "exact bytes" (String.length body) observation.body_bytes;
       check
         string
         "exact digest"
         (Agent_core_sha256.hex body)
         observation.body_sha256
     | None, _ -> fail "mock server did not capture the request body"
     | Some _, _ -> fail "request observer was not invoked exactly once");
    Eio.Switch.fail sw Exit
  with
  | Exit -> ()
;;

(* A direct HTTP call carrying an earlier admission must observe the input that
   the peer received, even if the two lists are structurally equal. *)
let test_request_input_binding () =
  Eio_main.run @@ fun env ->
  try Eio.Switch.run @@ fun sw ->
    List.iter (fun stream ->
      List.iter (fun replace ->
        let captured = ref None in
        let url =
          if stream
          then start_sse_server ~sw ~net:env#net ~capture_body:captured
                 openai_sse_with_llama_timings
          else start_mock_server ~sw ~net:env#net ~capture_body:captured (openai_response "ok")
        in
        let config = make_openai_config url in
        let serialized_request =
          Complete_common.serialize_http_request ~stream ~config ~messages ~tools:[]
          |> Result.get_ok
        in
        let admitted_body =
          Llm_transport.admit_http_body ~serialized_request ~stream ~config ~messages ~tools:[]
        in
        let sent =
          if replace then [ Types.user_msg "replacement" ] else List.map Fun.id messages
        in
        let bound = ref None in
        let request_wire_observer observation =
          bound := Some (observation,
                         Request_wire_observer.matches_input observation sent,
                         Request_wire_observer.matches_input observation messages);
          Ok ()
        in
        let result =
          if stream then
            (Complete_stream.complete_stream_http ~net:env#net ~config ~messages:sent ~tools:[]
               ~admitted_body ~request_wire_observer ~on_event:(fun _ -> ()) ()).result
          else
            fst (Complete_sync.complete_http ~net:env#net ~config ~messages:sent ~tools:[]
                   ~admitted_body ~request_wire_observer ()).result
        in
        check bool "HTTP call completed" true (Result.is_ok result);
        match !bound, !captured with
        | Some (observation, live, stale), Some body ->
          check bool "one caller input alone supplied the peer's first row" true
            (observation.message_rows =
               Some (Request_wire_observer.Chat
                       { history_length = 1; system_prefix = false; source_by_row = [0] }));
          check bool "exact list bound" true live;
          check bool "another list is unbound" false stale;
          check bool "binding expires when observer returns" false
            (Request_wire_observer.matches_input observation sent);
          check string "observed the bytes at the peer" (Agent_core_sha256.hex body)
            observation.body_sha256;
          let received =
            Yojson.Safe.Util.(Yojson.Safe.from_string body |> member "messages"
                              |> index 0 |> member "content" |> to_string)
          in
          check string "peer saw this request's input"
            (if replace then "replacement" else "hello") received
        | None, _ | Some _, None -> fail "missing HTTP input evidence")
        [ false; true ])
      [ false; true ];
    Eio.Switch.fail sw Exit
  with Exit -> ()
;;

let test_complete_invalid_uri_rejects_before_wire_observation () =
  Eio_main.run
  @@ fun env ->
  let observed_request_count = ref 0 in
  let request_wire_observer _observation =
    incr observed_request_count;
    Ok ()
  in
  match
    (Complete.complete
      ~net:env#net
      ~request_wire_observer
      ~config:(make_config "http://")
      ~messages
      ()).Llm_provider.Completion_outcome.result
  with
  | Error (Http_error.NetworkError { kind = Http_error.Unknown; _ }) ->
    check int "invalid URI produces no wire observation" 0 !observed_request_count
  | Ok _ -> fail "invalid URI reached provider dispatch"
  | Error _ -> fail "invalid URI returned the wrong typed error"
;;

(* ── complete: Openai compat ─────────────────────────── *)

let test_complete_openai_ok () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let url = start_mock_server ~sw ~net:env#net (openai_response "openai reply") in
    let config = make_openai_config url in
    match (Complete.complete ~net:env#net ~config ~messages ()).Llm_provider.Completion_outcome.result with
    | Ok resp ->
      let text =
        List.filter_map
          (function
            | Llm_provider.Types.Text s -> Some s
            | _ -> None)
          resp.content
        |> String.concat ""
      in
      check string "text" "openai reply" text;
      Eio.Switch.fail sw Exit
    | Error _ -> fail "expected Ok for openai"
  with
  | Exit -> ()
;;

let test_complete_openai_responses_sync_ok () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let url =
      start_mock_server ~sw ~net:env#net (openai_responses_tool_call_response ())
    in
    let config =
      Provider_config.make
        ~kind:Provider_config.OpenAI_compat
        ~model_id:"gpt-5.5"
        ~base_url:url
        ~request_path:"/v1/responses"
        ~temperature:0.0
        ~max_tokens:100
        ()
    in
    match (Complete.complete ~net:env#net ~config ~messages ()).Llm_provider.Completion_outcome.result with
    | Ok resp ->
      check bool "stop tool use" true (resp.stop_reason = Types.StopToolUse);
      (match resp.content with
       | [ Types.Thinking { content; _ }; Types.ToolUse { id; name; input } ] ->
         check string "reasoning" "Need a lookup." content;
         check string "tool id" "call_lookup" id;
         check string "tool name" "lookup" name;
         check
           string
           "tool arg"
           "weather"
           (Yojson.Safe.Util.member "q" input |> Yojson.Safe.Util.to_string)
       | _ -> fail "expected reasoning + tool use");
      (match resp.telemetry with
       | Some telemetry ->
         check (option int) "reasoning tokens" (Some 3) telemetry.reasoning_tokens
       | None -> fail "expected telemetry");
      Eio.Switch.fail sw Exit
    | Error _ -> fail "expected Ok for OpenAI Responses sync"
  with
  | Exit -> ()
;;

let test_complete_openai_responses_json_mode_body () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let captured = ref None in
    let url =
      start_mock_server
        ~sw
        ~net:env#net
        ~capture_body:captured
        (openai_responses_tool_call_response ())
    in
    let config =
      Provider_config.make
        ~kind:Provider_config.OpenAI_compat
        ~model_id:"gpt-5.5"
        ~base_url:url
        ~request_path:"/v1/responses"
        ~response_format:Types.JsonMode
        ~temperature:0.0
        ~max_tokens:100
        ()
    in
    (match (Complete.complete ~net:env#net ~config ~messages ()).Llm_provider.Completion_outcome.result with
     | Ok _ -> ()
     | Error _ -> fail "expected Ok for OpenAI Responses JSON mode");
    match !captured with
    | Some body ->
      let json = Yojson.Safe.from_string body in
      check
        string
        "responses text.format"
        "json_object"
        Yojson.Safe.Util.(
          json |> member "text" |> member "format" |> member "type" |> to_string);
      Eio.Switch.fail sw Exit
    | None -> fail "server did not capture request body"
  with
  | Exit -> ()
;;

let start_responses_sse_server ~sw ~net ?capture_body response_body =
  let port = fresh_port () in
  let handler _conn _req body =
    let request_body = Eio.Buf_read.(of_flow ~max_size:max_int body |> take_all) in
    Option.iter (fun seen -> seen := Some request_body) capture_body;
    let headers = Cohttp.Header.of_list [ "content-type", "text/event-stream" ] in
    Cohttp_eio.Server.respond_string ~status:`OK ~headers ~body:response_body ()
  in
  let socket =
    Eio.Net.listen
      net
      ~sw
      ~backlog:8
      ~reuse_addr:true
      (`Tcp (Eio.Net.Ipaddr.V4.loopback, port))
  in
  let server = Cohttp_eio.Server.make ~callback:handler () in
  Eio.Fiber.fork ~sw (fun () ->
    Cohttp_eio.Server.run socket server ~on_error:(fun _ -> ()));
  Printf.sprintf "http://127.0.0.1:%d" port
;;

let openai_responses_sse_tool_call_response () =
  "event: response.created\n\
   data: \
   {\"type\":\"response.created\",\"response\":{\"id\":\"resp-stream-1\",\"model\":\"gpt-5.5\",\"status\":\"in_progress\",\"usage\":null}}\n\n\
   event: response.reasoning_summary_text.delta\n\
   data: \
   {\"type\":\"response.reasoning_summary_text.delta\",\"item_id\":\"rs_1\",\"output_index\":0,\"summary_index\":0,\"delta\":\"Need \
   a lookup.\"}\n\n\
   event: response.output_item.added\n\
   data: \
   {\"type\":\"response.output_item.added\",\"output_index\":1,\"item\":{\"id\":\"fc_1\",\"type\":\"function_call\",\"call_id\":\"call_lookup\",\"name\":\"lookup\",\"arguments\":\"\"}}\n\n\
   event: response.function_call_arguments.delta\n\
   data: \
   {\"type\":\"response.function_call_arguments.delta\",\"output_index\":1,\"item_id\":\"fc_1\",\"delta\":\"{\\\"q\\\":\\\"weather\\\"}\"}\n\n\
   event: response.completed\n\
   data: \
   {\"type\":\"response.completed\",\"response\":{\"id\":\"resp-stream-1\",\"model\":\"gpt-5.5\",\"status\":\"completed\",\"output\":[{\"id\":\"rs_1\",\"type\":\"reasoning\",\"summary\":[{\"type\":\"summary_text\",\"text\":\"Need \
   a \
   lookup.\"}],\"encrypted_content\":\"enc_reasoning_1\"},{\"id\":\"fc_1\",\"type\":\"function_call\",\"call_id\":\"call_lookup\",\"name\":\"lookup\",\"arguments\":\"{\\\"q\\\":\\\"weather\\\"}\"}],\"usage\":{\"input_tokens\":12,\"output_tokens\":8,\"input_tokens_details\":{\"cached_tokens\":2}}}}\n\n"
;;

let test_complete_stream_openai_responses_ok () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let url =
      start_responses_sse_server
        ~sw
        ~net:env#net
        (openai_responses_sse_tool_call_response ())
    in
    let config =
      Provider_config.make
        ~kind:Provider_config.OpenAI_compat
        ~model_id:"gpt-5.5"
        ~base_url:url
        ~request_path:"/v1/responses"
        ~temperature:0.0
        ~max_tokens:100
        ()
    in
    let events = ref [] in
    match
      (Complete.complete_stream
        ~net:env#net
        ~config
        ~messages
        ~on_event:(fun evt -> events := evt :: !events)
        ()).Llm_provider.Completion_outcome.result
    with
    | Ok resp ->
      check string "stream id" "resp-stream-1" resp.id;
      check bool "stop tool use" true (resp.stop_reason = Types.StopToolUse);
      check bool "events emitted" true (List.length !events >= 5);
      check bool "explicit final reasoning snapshot delivered" true
        (List.exists
           (function
             | Types.ContentBlockDelta
                 { index = 0; delta = Types.RedactedThinkingSnapshot _ } -> true
             | _ -> false)
           !events);
      (match resp.content with
       | [ Types.RedactedThinking raw_reasoning; Types.ToolUse { id; name; input } ] ->
         let reasoning = Yojson.Safe.from_string raw_reasoning in
         check
           string
           "reasoning type"
           "reasoning"
           (Yojson.Safe.Util.member "type" reasoning |> Yojson.Safe.Util.to_string);
         check
           string
           "encrypted reasoning"
           "enc_reasoning_1"
           (Yojson.Safe.Util.member "encrypted_content" reasoning
            |> Yojson.Safe.Util.to_string);
         check string "tool id" "call_lookup" id;
         check string "tool name" "lookup" name;
         check
           string
           "tool arg"
           "weather"
           (Yojson.Safe.Util.member "q" input |> Yojson.Safe.Util.to_string)
       | _ -> fail "expected redacted reasoning + tool use");
      (match resp.usage with
       | Some usage ->
         check int "input tokens" 12 usage.input_tokens;
         check int "output tokens" 8 usage.output_tokens;
         check int "cached tokens" 2 usage.cache_read_input_tokens
       | None -> fail "expected usage");
      Eio.Switch.fail sw Exit
    | Error error ->
      failf "expected Ok for Responses streaming, got %s"
        (match error with
         | Http_error.NetworkError { message; _ }
         | Http_error.Connect_failed { message; _ }
         | Http_error.TimeoutError { message; _ }
         | Http_error.ProviderTerminal { message; _ }
         | Http_error.ProviderFailure { message; _ } -> message
         | Http_error.HttpError { code; body; _ } ->
           Printf.sprintf "HTTP %d: %s" code (Http_error.refusal_body_text body)
         | Http_error.AcceptRejected { reason } -> reason)
  with
  | Exit -> ()
;;

let test_complete_trace_context_headers () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let seen = ref None in
    let url =
      start_header_capture_server ~sw ~net:env#net ~seen (anthropic_response "ok")
    in
    let config =
      { (make_config url) with
        Provider_config.headers = [ "traceparent", "stale"; "x-custom", "yes" ]
      }
    in
    let trace_context =
      [ "traceparent", "00-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa-bbbbbbbbbbbbbbbb-01"
      ; "tracestate", "vendor=value"
      ]
    in
    (match (Complete.complete ~net:env#net ~config ~messages ~trace_context ()).Llm_provider.Completion_outcome.result with
     | Ok _ -> ()
     | Error _ -> fail "expected Ok");
    match !seen with
    | Some (traceparent, tracestate, custom) ->
      check
        (option string)
        "traceparent"
        (Some "00-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa-bbbbbbbbbbbbbbbb-01")
        traceparent;
      check (option string) "tracestate" (Some "vendor=value") tracestate;
      check (option string) "custom header preserved" (Some "yes") custom;
      Eio.Switch.fail sw Exit
    | None -> fail "server did not capture headers"
  with
  | Exit -> ()
;;

let test_complete_openai_mlx_vlm_telemetry () =
  Eio_main.run
  @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  try
    Eio.Switch.run
    @@ fun sw ->
    let url =
      start_mock_server
        ~sw
        ~net:env#net
        ~delay_sec:0.02
        ~clock
        (openai_mlx_vlm_response "mlx reply")
    in
    let config = make_openai_config url in
    match (Complete.complete ~net:env#net ~config ~messages ()).Llm_provider.Completion_outcome.result with
    | Ok resp ->
      let text =
        List.filter_map
          (function
            | Llm_provider.Types.Text s -> Some s
            | _ -> None)
          resp.content
        |> String.concat ""
      in
      check string "text" "mlx reply" text;
      (match resp.usage with
       | Some usage ->
         check int "input_tokens" 11 usage.input_tokens;
         check int "output_tokens" 5 usage.output_tokens
       | None -> fail "expected usage");
      (match resp.telemetry with
       | Some t ->
         check
           bool
           "latency patched"
           true
           (Option.value ~default:0 t.request_latency_ms > 0);
         check (option string) "canonical model id" (Some "gpt-4") t.canonical_model_id;
         check (option (float 0.001)) "peak memory" (Some 52.66) t.peak_memory_gb;
         (match t.timings with
          | Some timings ->
            check
              (option (float 0.001))
              "prompt tps"
              (Some 21.55)
              timings.prompt_per_second;
            check
              (option (float 0.001))
              "generation tps"
              (Some 81.56)
              timings.predicted_per_second
          | None -> fail "expected timings")
       | None -> fail "expected telemetry");
      Eio.Switch.fail sw Exit
    | Error _ -> fail "expected Ok for mlx-vlm openai compat"
  with
  | Exit -> ()
;;

let test_complete_sync_latency_uses_injected_clock () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let clock = Eio_mock.Clock.make () in
    Eio_mock.Clock.set_time clock 10.0;
    let url =
      start_mock_server
        ~sw
        ~net:env#net
        ~on_request:(fun () -> Eio_mock.Clock.set_time clock 11.25)
        (anthropic_response "clocked")
    in
    let config = make_config url in
    match (Complete.complete ~net:env#net ~clock ~config ~messages ()).Llm_provider.Completion_outcome.result with
    | Ok resp ->
      (match resp.telemetry with
       | Some telemetry ->
         check
           (option int)
           "latency from injected clock"
           (Some 1250)
           telemetry.request_latency_ms
       | None -> fail "expected telemetry");
      Eio.Switch.fail sw Exit
    | Error _ -> fail "expected Ok"
  with
  | Exit -> ()
;;

let test_latency_counter_validates_injected_clock () =
  let clock = Eio_mock.Clock.make () in
  Eio_mock.Clock.set_time clock 10.0;
  let counter = Complete_common.start_latency_counter ~clock () in
  Eio_mock.Clock.set_time clock 9.0;
  let sample () = Complete_common.latency_ms_int counter in
  check (option int) "clock moved backwards" None (sample ());
  Eio_mock.Clock.set_time clock 10.;
  check (option int) "same tick" (Some 0) (sample ());
  Eio_mock.Clock.set_time clock 11.;
  check (option int) "valid again" (Some 1000) (sample ());
  Eio_mock.Clock.set_time clock (float_of_int max_int);
  check (option int) "unrepresentable milliseconds" None (sample ());
  Eio_mock.Clock.set_time clock Float.max_float;
  check (option (float 0.)) "overflow in milliseconds" None
    (Complete_common.latency_ms_float counter)
;;

let test_complete_kimi_path_override_stays_anthropic_codec () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let captured_body = ref None in
    let captured_path = ref None in
    let url =
      start_mock_server
        ~sw
        ~net:env#net
        ~capture_body:captured_body
        ~capture_path:captured_path
        (anthropic_response "kimi sync")
    in
    let request_path = "/v1/chat/completions" in
    (match
       (Complete.complete
         ~net:env#net
         ~config:(make_kimi_config ~request_path url)
         ~messages
         ()).Llm_provider.Completion_outcome.result
     with
     | Ok resp -> check string "Kimi sync text" "kimi sync" (text_of_response resp)
     | Error _ -> fail "expected Kimi sync Anthropic Messages response to parse");
    check_kimi_anthropic_request
      ~expected_path:request_path
      ~stream:false
      ~captured_body:!captured_body
      ~captured_path:!captured_path;
    Eio.Switch.fail sw Exit
  with
  | Exit -> ()
;;

let test_complete_openai_compatible_kimi_uses_openai_codec () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let captured_body = ref None in
    let captured_path = ref None in
    let url =
      start_mock_server
        ~sw
        ~net:env#net
        ~capture_body:captured_body
        ~capture_path:captured_path
        (openai_response "kimi openai")
    in
    let config =
      Provider_config.make
        ~kind:Provider_config.OpenAI_compat
        ~model_id:"kimi-for-coding"
        ~base_url:url
        ~request_path:"/v1/chat/completions"
        ~system_prompt:"Kimi OpenAI system"
        ~max_tokens:100
        ()
    in
    (match (Complete.complete ~net:env#net ~config ~messages ()).Llm_provider.Completion_outcome.result with
     | Ok resp -> check string "Kimi OpenAI text" "kimi openai" (text_of_response resp)
     | Error _ -> fail "expected OpenAI-compatible Kimi response to parse");
    (match !captured_path with
     | Some path -> check string "Kimi OpenAI path" "/v1/chat/completions" path
     | None -> fail "server did not capture OpenAI-compatible Kimi path");
    (match !captured_body with
     | Some body ->
       let json = Yojson.Safe.from_string body in
       let open Yojson.Safe.Util in
       check bool "no Anthropic top-level system" true (json |> member "system" = `Null);
       (match json |> member "messages" |> to_list with
        | first_message :: _ ->
          check
            string
            "OpenAI system message"
            "system"
            (first_message |> member "role" |> to_string)
        | [] -> fail "OpenAI-compatible request omitted messages")
     | None -> fail "server did not capture OpenAI-compatible Kimi body");
    Eio.Switch.fail sw Exit
  with
  | Exit -> ()
;;

let check_accept_rejected ~label ~needle = function
  | Error (Http_error.AcceptRejected { reason }) ->
    check bool (label ^ " reason") true (Agent_core_strings.contains_substring ~needle:needle ~haystack:reason)
  | Ok _ -> failf "%s unexpectedly succeeded" label
  | Error _ -> failf "%s returned a non-AcceptRejected error" label
;;

let test_complete_rejects_unsupported_reasoning_before_io () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let request_count = ref 0 in
    let base_url =
      start_mock_server
        ~sw
        ~net:env#net
        ~on_request:(fun () -> incr request_count)
        (anthropic_response "must not arrive")
    in
    let capabilities =
      { Capabilities.gemini_capabilities with
        accepted_reasoning_efforts = Some [ Reasoning_effort.Low ]
      }
    in
    let config =
      Provider_config.make
        ~kind:Provider_config.Gemini
        ~model_id:"explicit-gemini-contract"
        ~base_url
        ~reasoning_effort:Reasoning_effort.High
        ~model_capabilities_override:capabilities
        ()
    in
    check_accept_rejected
      ~label:"sync unsupported reasoning effort"
      ~needle:"does not accept reasoning effort"
      ((Complete.complete ~net:env#net ~config ~messages ())).Llm_provider.Completion_outcome.result;
    check_accept_rejected
      ~label:"stream unsupported reasoning effort"
      ~needle:"does not accept reasoning effort"
      ((Complete.complete_stream
         ~net:env#net
         ~config
         ~messages
         ~on_event:(fun _ -> ())
         ())).Llm_provider.Completion_outcome.result;
    check int "unsupported effort performs no HTTP request" 0 !request_count;
    Eio.Switch.fail sw Exit
  with
  | Exit -> ()
;;

let test_complete_rejects_missing_anthropic_output_ceiling_before_io () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let request_count = ref 0 in
    let base_url =
      start_mock_server
        ~sw
        ~net:env#net
        ~on_request:(fun () -> incr request_count)
        (anthropic_response "must not arrive")
    in
    let config =
      Provider_config.make
        ~kind:Provider_config.Anthropic
        ~model_id:"undeclared-anthropic-model"
        ~base_url
        ()
    in
    check_accept_rejected
      ~label:"sync missing Anthropic output ceiling"
      ~needle:"requires max_tokens"
      ((Complete.complete ~net:env#net ~config ~messages ())).Llm_provider.Completion_outcome.result;
    check_accept_rejected
      ~label:"stream missing Anthropic output ceiling"
      ~needle:"requires max_tokens"
      ((Complete.complete_stream
         ~net:env#net
         ~config
         ~messages
         ~on_event:(fun _ -> ())
         ())).Llm_provider.Completion_outcome.result;
    check int "missing output ceiling performs no HTTP request" 0 !request_count;
    Eio.Switch.fail sw Exit
  with
  | Exit -> ()
;;

(* ── Runner ──────────────────────────────────────────── *)

let test_responses_tool_images_on_http ~stream () =
  let open Types in
  let inline_image =
    Image { media_type = "image/png"; source = Base64 "aW1hZ2U=" }
  in
  let url_image =
    Image { media_type = "image/png"; source = Url "https://images.invalid/reference.png" }
  in
  let file_image =
    Image { media_type = "image/png"; source = File_id "file_fixture_image" }
  in
  let failed =
    Tool_failed { failure_kind = Reported_tool_error; error_class = Some Transient }
  in
  let nested_error =
    ToolResult
      { tool_use_id = "nested-error"; content = "capture incomplete"; outcome = failed
      ; json = None
      ; content_blocks = Some [ Text "nested before"; inline_image; Text "nested after" ] }
  in
  let nested_parent =
    ToolResult
      { tool_use_id = "nested-parent"; content = ""; outcome = Tool_succeeded
      ; json = None
      ; content_blocks = Some [ Text "parent before"; nested_error; url_image; file_image
                              ; Text "parent after" ] }
  in
  let nested_text =
    ToolResult
      { tool_use_id = "nested-text"; content = "nested failure"; outcome = failed
      ; json = None; content_blocks = Some [ Text "nested failure" ] }
  in
  let cases =
    [ "mixed", Tool_succeeded, "captured images",
        Some [ Text "first"; inline_image; Text "middle"; url_image; file_image; Text "last" ]
    ; "image_only", Tool_succeeded, "", Some [ inline_image ]
    ; "failed_image", failed, "capture incomplete",
        Some [ Text "capture incomplete"; inline_image ]
    ; "plain_failure", failed, "camera unavailable", None
    ; "text_blocks", Tool_succeeded, "still text", Some [ Text "still text" ]
    ; "empty_blocks", Tool_succeeded, "", Some []
    ; "audio_and_image", Tool_succeeded, "mixed media",
        Some [ Audio { media_type = "audio/wav"; source = Base64 "YXVkaW8=" }
             ; inline_image ]
    ; "nested_only", Tool_succeeded, "", Some [ nested_parent ]
    ; "direct_and_nested", Tool_succeeded, "",
        Some [ Text "outer before"; file_image; nested_error; Text "outer after"; url_image ]
    ; "nested_without_image", failed, "nested failure", Some [ nested_text ]
    ]
  in
  let history =
    make_message ~role:User [ Text "earlier image"; url_image ]
    :: List.concat_map
         (fun (id, outcome, content, content_blocks) ->
            [ make_message ~role:Assistant
                [ ToolUse { id; name = "capture"; input = `Assoc [] } ]
            ; make_message ~role:Tool
                [ ToolResult { tool_use_id = id; content; outcome; json = None
                             ; content_blocks } ] ])
         cases
    @ [ user_msg "Compare with the earlier image." ]
  in
  let text value = `Assoc [ "type", `String "input_text"; "text", `String value ] in
  let inline =
    `Assoc [ "type", `String "input_image"
           ; "image_url", `String "data:image/png;base64,aW1hZ2U=" ]
  in
  let url =
    `Assoc [ "type", `String "input_image"
           ; "image_url", `String "https://images.invalid/reference.png" ]
  in
  let file =
    `Assoc [ "type", `String "input_image"; "file_id", `String "file_fixture_image" ]
  in
  let nested_error_parts =
    [ text {|Begin nested tool result {"tool_use_id":"nested-error","is_error":true}|}
    ; text "nested before"; inline; text "nested after"
    ; text {|End nested tool result {"tool_use_id":"nested-error","is_error":true}|} ]
  in
  let expected_outputs =
    [ "mixed", `List [ text "first"; inline; text "middle"; url; file; text "last" ]
    ; "image_only", `List [ inline ]
    ; "failed_image", `List [ text "capture incomplete"; inline ]
    ; "plain_failure", `String "camera unavailable"
    ; "text_blocks", `String {|[{"type":"text","text":"still text"}]|}
    ; "empty_blocks", `String "[]"
    ; "audio_and_image",
        `List [ text {|{"type":"audio","source":{"type":"base64","media_type":"audio/wav","data":"YXVkaW8="}}|}
              ; inline ]
    ; "nested_only",
        `List
          ([ text {|Begin nested tool result {"tool_use_id":"nested-parent","is_error":false}|}
           ; text "parent before" ]
           @ nested_error_parts
           @ [ url; file; text "parent after"
             ; text {|End nested tool result {"tool_use_id":"nested-parent","is_error":false}|} ])
    ; "direct_and_nested",
        `List ([ text "outer before"; file ] @ nested_error_parts
               @ [ text "outer after"; url ])
    ; "nested_without_image",
        `String {|[{"type":"tool_result","tool_use_id":"nested-text","content":[{"type":"text","text":"nested failure"}],"is_error":true}]|}
    ]
  in
  Eio_main.run @@ fun env ->
  try
    Eio.Switch.run @@ fun sw ->
    let captured = ref None in
    let base_url =
      if stream then
        start_responses_sse_server ~sw ~net:env#net ~capture_body:captured
          (openai_responses_sse_tool_call_response ())
      else
        start_mock_server ~sw ~net:env#net ~capture_body:captured
          (openai_responses_tool_call_response ())
    in
    let config =
      Provider_config.make ~kind:Provider_config.OpenAI_compat ~model_id:"gpt-5.5"
        ~base_url ~request_path:"/v1/responses" ~temperature:0.0 ~max_tokens:100 ()
    in
    let result =
      if stream then
        (Complete.complete_stream ~net:env#net ~config ~messages:history
          ~on_event:(fun _ -> ()) ()).Llm_provider.Completion_outcome.result
      else (Complete.complete ~net:env#net ~config ~messages:history ()).Llm_provider.Completion_outcome.result
    in
    (match result with Ok _ -> () | Error _ -> fail "Responses fixture completion failed");
    let body = match !captured with
      | Some body -> Yojson.Safe.from_string body
      | None -> fail "Responses HTTP fixture received no request"
    in
    let open Yojson.Safe.Util in
    let input = body |> member "input" |> to_list in
    let check_json label expected actual =
      check bool label true (Yojson.Safe.equal expected actual)
    in
    check_json "historical user image remains native"
      (`List [ text "earlier image"; url ]) (List.hd input |> member "content");
    let tool_items = List.tl input |> List.rev |> List.tl |> List.rev in
    check int "every tool call and output remains in order"
      (2 * List.length expected_outputs) (List.length tool_items);
    List.iteri (fun index (id, output) ->
      check_json (id ^ " call identity")
        (`Assoc [ "type", `String "function_call"; "call_id", `String id
                ; "name", `String "capture"; "arguments", `String "{}" ])
        (List.nth tool_items (2 * index));
      check_json (id ^ " output preserves content and pairing")
        (`Assoc [ "type", `String "function_call_output"; "call_id", `String id
                ; "output", output ])
        (List.nth tool_items ((2 * index) + 1))) expected_outputs;
    check_json "followup stays after all tool outputs"
      (`List [ text "Compare with the earlier image." ])
      (List.hd (List.rev input) |> member "content");
    Eio.Switch.fail sw Exit
  with Exit -> ()
;;

let test_anthropic_image_sources_on_http ~stream () =
  let open Types in
  let images =
    [ Image { media_type = "image/png"; source = Base64 "aW1hZ2U=" }
    ; Image { media_type = "application/octet-stream"
            ; source = Url "https://images.invalid/reference.png" }
    ; Image { media_type = "application/octet-stream"
            ; source = File_id "file_fixture_image" }
    ]
  in
  let image source = `Assoc [ "type", `String "image"; "source", source ] in
  let expected_images =
    [ image (`Assoc [ "type", `String "base64"; "media_type", `String "image/png"
                   ; "data", `String "aW1hZ2U=" ])
    ; image (`Assoc [ "type", `String "url"
                   ; "url", `String "https://images.invalid/reference.png" ])
    ; image (`Assoc [ "type", `String "file"; "file_id", `String "file_fixture_image" ])
    ]
  in
  let history =
    [ make_message ~role:User images
    ; assistant_msg "Remembered the earlier images."
    ; user_msg "Inspect another image before comparing."
    ; make_message ~role:Assistant
        [ ToolUse { id = "inspect-1"; name = "inspect_image"; input = `Assoc [] } ]
    ; make_message ~role:Tool
        [ ToolResult
            { tool_use_id = "inspect-1"; content = "image result"
            ; outcome = Tool_succeeded; json = None
            ; content_blocks = Some (Text "image result" :: images) } ]
    ; user_msg "Compare these with the earlier images."
    ]
  in
  Eio_main.run @@ fun env ->
  try
    Eio.Switch.run @@ fun sw ->
    let captured = ref None in
    let url =
      if stream then
        start_sse_server ~sw ~net:env#net ~capture_body:captured
          (anthropic_sse_response "accepted images")
      else
        start_mock_server ~sw ~net:env#net ~capture_body:captured
          (anthropic_response "accepted images")
    in
    let config = make_config url in
    let result =
      if stream then
        (Complete.complete_stream ~net:env#net ~config ~messages:history
          ~on_event:(fun _ -> ()) ()).Llm_provider.Completion_outcome.result
      else (Complete.complete ~net:env#net ~config ~messages:history ()).Llm_provider.Completion_outcome.result
    in
    (match result with Ok _ -> () | Error _ -> fail "fixture completion failed");
    let body = match !captured with
      | Some body -> Yojson.Safe.from_string body
      | None -> fail "HTTP fixture received no request"
    in
    let open Yojson.Safe.Util in
    let messages = body |> member "messages" |> to_list in
    check (list string) "history, tool result and caller followup retain their boundaries"
      [ "user"; "assistant"; "user"; "assistant"; "user"; "user" ]
      (List.map (fun message -> message |> member "role" |> to_string) messages);
    let check_json label expected actual =
      check bool label true (Yojson.Safe.equal expected actual)
    in
    check_json "earlier user image sources are native on the outgoing wire"
      (`List expected_images) (List.hd messages |> member "content");
    let tool_followup = List.nth messages 4 in
    check string "tool result becomes an Anthropic user message" "user"
      (tool_followup |> member "role" |> to_string);
    check_json "tool images stay native without absorbing caller followup"
      (`List
        [ `Assoc
            [ "type", `String "tool_result"; "tool_use_id", `String "inspect-1"
            ; "content", `List
                (`Assoc [ "type", `String "text"; "text", `String "image result" ]
                 :: expected_images)
            ; "is_error", `Bool false ] ])
      (tool_followup |> member "content");
    check_json "caller followup remains a separate user message after the tool result"
      (`List [ `Assoc [ "type", `String "text"
                     ; "text", `String "Compare these with the earlier images." ] ])
      (List.nth messages 5 |> member "content");
    Eio.Switch.fail sw Exit
  with Exit -> ()
;;

let test_refresh_failure_prevents_http () =
  Eio_main.run (fun env ->
    try Eio.Switch.run (fun sw ->
      let calls = ref 0 in
      let endpoint = start_mock_server ~sw ~net:env#net ~on_request:(fun () -> incr calls)
        (anthropic_response "must not arrive") in
      let config = Provider_config.make ~kind:Gemini ~model_id:"fixture-gemini" ~base_url:endpoint
        ~auth_scheme:Bearer_token ~api_key:"stale-token"
        ~credential_source:(Refreshable_credential (fun () -> Error Credential_unavailable))
        ~model_capabilities_override:Capabilities.gemini_capabilities () in
      List.iter (fun stream ->
        let result = if stream then (Complete.complete_stream ~net:env#net ~config ~messages
          ~on_event:(fun _ -> ()) ()).Llm_provider.Completion_outcome.result else (Complete.complete ~net:env#net ~config ~messages ()).Llm_provider.Completion_outcome.result in
        match result with
        | Error (Http_error.AcceptRejected { reason }) ->
          check string "safe refusal" "Provider credential refresh is unavailable" reason
        | _ -> fail "refresh failure must reject before dispatch") [false; true];
      check int "no stale or anonymous request" 0 !calls;
      Eio.Switch.fail sw Exit)
    with Exit -> ())
;;

let test_vertex_native_transport () =
  List.iter (fun stream ->
    Eio_main.run (fun env ->
      try Eio.Switch.run (fun sw ->
        let response = {|{"candidates":[{"content":{"role":"model","parts":[{"functionCall":{"name":"inspect_workspace","args":{}}}]},"finishReason":"STOP"}],"usageMetadata":{"promptTokenCount":2,"candidatesTokenCount":3,"totalTokenCount":5}}|} in
        let response = if stream then "data: " ^ response ^ "\n\n" else response in
        let seen_body = ref None and seen_path = ref None and seen_headers = ref None in
        let endpoint = start_mock_server ~sw ~net:env#net ~capture_body:seen_body
            ~capture_path:seen_path ~capture_headers:seen_headers response in
        let refreshes = ref 0 in
        let credential_source = Provider_config.Refreshable_credential (fun () ->
          incr refreshes;
          Ok (Secret.of_string "fixture-access-token")) in
        let config = Provider_config.make ~kind:Gemini ~model_id:"fixture-gemini"
            ~base_url:(endpoint ^ "/v1/projects/fixture/locations/global/publishers/google")
            ~auth_scheme:Bearer_token ~api_key:"stale-token-must-not-be-used" ~credential_source
            ~model_capabilities_override:Capabilities.gemini_capabilities () in
        let tools = [`Assoc ["name", `String "inspect_workspace";
          "description", `String "Inspect workspace";
          "input_schema", `Assoc ["type", `String "object"; "properties", `Assoc []]]] in
        let http_events = ref [] in
        let http_observer = Http_request_observer.create (fun event -> http_events := event :: !http_events; Ok ()) in
        let result = Http_request_observer.with_observer http_observer (fun () ->
          if stream then (Complete.complete_stream ~net:env#net ~config
            ~messages ~tools ~on_event:(fun _ -> ()) ()).Llm_provider.Completion_outcome.result
          else (Complete.complete ~net:env#net ~config ~messages ~tools ()).Llm_provider.Completion_outcome.result) in
        (match result with
         | Error _ -> fail "native Vertex-shaped transport failed"
         | Ok response -> check bool "native function call survives transport" true
             (response.Types.stop_reason = Types.StopToolUse));
        check int "refresh executed at actual HTTP dispatch" 1 !refreshes;
        let headers = Option.get !seen_headers in
        check (option string) "OAuth Authorization" (Some "Bearer fixture-access-token")
          (Cohttp.Header.get headers "authorization");
        check (option string) "no Gemini API key header" None
          (Cohttp.Header.get headers "x-goog-api-key");
        check (option string) "native publisher method path"
          (Some ("/v1/projects/fixture/locations/global/publishers/google/models/fixture-gemini:"
            ^ if stream then "streamGenerateContent" else "generateContent")) !seen_path;
        check_observed_request_metadata ~body:(Option.get !seen_body) http_events;
        let body = Option.get !seen_body |> Yojson.Safe.from_string in
        check bool "native contents, not chat-completions messages" true
          (Yojson.Safe.Util.member "contents" body <> `Null
           && Yojson.Safe.Util.member "messages" body = `Null);
        check bool "native function declarations" true
          (Yojson.Safe.Util.member "tools" body <> `Null);
        Eio.Switch.fail sw Exit)
      with Exit -> ())) [false; true]
;;

let suites =
  [ ( "Vertex native"
    , [ test_case "OAuth native sync and streaming tool response" `Quick test_vertex_native_transport
      ; test_case "refresh failure blocks HTTP" `Quick test_refresh_failure_prevents_http
      ] )
  ; ( "Responses tool image wire"
    , [ test_case "sync native tool images and history" `Quick
            (test_responses_tool_images_on_http ~stream:false)
      ; test_case "stream native tool images and history" `Quick
            (test_responses_tool_images_on_http ~stream:true)
      ] )
  ; ( "anthropic image wire"
    , [ test_case "sync history and tool image source carriers" `Quick
            (test_anthropic_image_sources_on_http ~stream:false)
      ; test_case "stream history and tool image source carriers" `Quick
            (test_anthropic_image_sources_on_http ~stream:true)
      ] )
  ; ( "sync answers"
    , [ test_case "anthropic ok" `Quick test_complete_anthropic_ok
      ; test_case
            "Kimi path override stays Anthropic"
            `Quick
            test_complete_kimi_path_override_stays_anthropic_codec
      ; test_case
            "OpenAI-compatible Kimi uses OpenAI codec"
            `Quick
            test_complete_openai_compatible_kimi_uses_openai_codec
      ; test_case
            "HTTP rejects typed empty completion"
            `Quick
            test_complete_http_rejects_typed_empty_completion
      ; test_case "HTTP preserves content-free terminal" `Quick
            test_complete_http_preserves_content_free_terminal
      ; test_case
            "wire observer sees exact sync body"
            `Quick
            test_complete_request_wire_observer_sees_exact_sync_body
      ; test_case "HTTP binds Chat rows to the exact admitted input" `Quick
            test_request_input_binding
      ; test_case
            "invalid URI rejects before wire observation"
            `Quick
            test_complete_invalid_uri_rejects_before_wire_observation
      ; test_case "openai ok" `Quick test_complete_openai_ok
      ; test_case
            "openai responses sync ok"
            `Quick
            test_complete_openai_responses_sync_ok
      ; test_case
            "openai responses json mode body"
            `Quick
            test_complete_openai_responses_json_mode_body
      ; test_case
            "openai responses stream ok"
            `Quick
            test_complete_stream_openai_responses_ok
      ; test_case
            "openai mlx-vlm telemetry"
            `Quick
            test_complete_openai_mlx_vlm_telemetry
      ; test_case
            "sync latency uses injected clock"
            `Quick
            test_complete_sync_latency_uses_injected_clock
      ; test_case
            "latency validates injected clock"
            `Quick
            test_latency_counter_validates_injected_clock
      ; test_case "trace context headers" `Quick test_complete_trace_context_headers
      ; test_case
            "unsupported reasoning rejects before sync or stream I/O"
            `Quick
            test_complete_rejects_unsupported_reasoning_before_io
      ; test_case
            "missing Anthropic output ceiling rejects before sync or stream I/O"
            `Quick
            test_complete_rejects_missing_anthropic_output_ceiling_before_io
      ] )
  ]
