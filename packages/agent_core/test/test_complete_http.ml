(** HTTP-level tests for Complete module using mock cohttp-eio server.
    Tests one-shot complete and complete_stream.
    No real LLM calls — all responses are canned JSON. *)

open Alcotest
open Llm_provider

let check_observed_request_metadata ~body events =
  let entered = List.filter_map (fun (event : Http_request_observer.event) -> match event.phase with
    | Client_entered {tool_inventory;request_components;_} -> Some (tool_inventory,request_components)
    | Dispatch_entered | Response_headers_received _ | Client_finished _ -> None) !events in
  let actual, components = match entered with
    | [(Some tools,Some components)] -> tools,components
    | _ -> fail "one observed native request metadata record required" in
  (match Yojson.Safe.from_string body, components with
   | `Assoc fields, Json_object_members {members;framing_bytes} ->
       check (list string) "peer field occurrence order" (List.map fst fields)
         (List.map (fun (member : Http_request_observer.request_member) -> member.name) members);
       check int "component bytes account for the exact peer body" (String.length body)
         (framing_bytes + List.fold_left (fun bytes (member : Http_request_observer.request_member) ->
            bytes + member.wire_bytes) 0 members);
       List.iter2 (fun (_,value) (member : Http_request_observer.request_member) ->
         let json = Yojson.Safe.to_string value in
         check int "actual peer value bytes" (String.length json) member.value_json_bytes;
         check string "actual peer value digest" Agent_core_sha256.(digest_string json |> to_hex)
           member.value_json_sha256) fields members
   | _ -> fail "component observation was unavailable for an actual compact JSON request");
  match Yojson.Safe.Util.member "tools" (Yojson.Safe.from_string body),actual with
  | `Null, No_tools_member -> ()
  | (`List entries as tools), Tools_member {wire_entries;json_bytes;json_sha256} ->
    let json = Yojson.Safe.to_string tools in
    check int "actual wire entries, including provider wrappers" (List.length entries) wire_entries;
    check int "actual peer tool encoding bytes" (String.length json) json_bytes;
    check string "actual peer tool encoding digest" Agent_core_sha256.(digest_string json |> to_hex) json_sha256
  | _ -> fail "observed inventory did not describe the actual received tools"
;;

(* ── Mock server ─────────────────────────────────────── *)

let anthropic_response ?(id = "msg-1") ?(model = "mock") ?(stop_reason = "end_turn") text =
  Printf.sprintf
    {|{"id":"%s","type":"message","role":"assistant","model":"%s","content":[{"type":"text","text":"%s"}],"stop_reason":"%s","usage":{"input_tokens":10,"output_tokens":5,"cache_creation_input_tokens":0,"cache_read_input_tokens":0}}|}
    id
    model
    text
    stop_reason
;;

let anthropic_empty_response stop_reason =
  Printf.sprintf
    {|{"id":"msg-empty","type":"message","role":"assistant","model":"mock","content":[],"stop_reason":"%s","usage":{"input_tokens":10,"output_tokens":0}}|}
    stop_reason
;;

let anthropic_empty_sse stop_reason =
  Printf.sprintf
    "event: message_start\n\
     data: \
     {\"type\":\"message_start\",\"message\":{\"id\":\"msg-empty\",\"type\":\"message\",\"role\":\"assistant\",\"model\":\"mock\",\"content\":[],\"stop_reason\":null,\"usage\":{\"input_tokens\":10,\"output_tokens\":0}}}\n\n\
     event: message_delta\n\
     data: \
     {\"type\":\"message_delta\",\"delta\":{\"stop_reason\":\"%s\"},\"usage\":{\"output_tokens\":0}}\n\n\
     event: message_stop\n\
     data: {\"type\":\"message_stop\"}\n\n"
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

let ollama_tool_call_response () =
  {|{"model":"qwen3:8b","done":true,"done_reason":"tool_calls",
     "message":{"role":"assistant","content":"",
       "tool_calls":[
         {"function":{"index":0,"name":"get_temperature","arguments":{"city":"New York"}}},
         {"function":{"index":1,"name":"get_conditions","arguments":{"city":"London"}}}
       ]}}|}
;;

let fresh_port () =
  let s = Unix.socket Unix.PF_INET Unix.SOCK_STREAM 0 in
  Unix.setsockopt s Unix.SO_REUSEADDR true;
  Unix.bind s (Unix.ADDR_INET (Unix.inet_addr_loopback, 0));
  let port =
    match Unix.getsockname s with
    | Unix.ADDR_INET (_, p) -> p
    | _ -> failwith "not inet"
  in
  Unix.close s;
  port
;;

let start_mock_server
      ~sw
      ~net
      ?(status = `OK)
      ?(delay_sec = 0.0)
      ?clock
      ?capture_body
      ?capture_path
      ?capture_headers
      ?on_request
      ?response_headers
      response_body
  =
  let port = fresh_port () in
  let handler _conn req body =
    let request_body = Eio.Buf_read.(of_flow ~max_size:max_int body |> take_all) in
    (match capture_body with
     | Some seen -> seen := Some request_body
     | None -> ());
    (match capture_path with
     | Some seen -> seen := Some (Cohttp.Request.uri req |> Uri.path)
     | None -> ());
    (match capture_headers with Some seen -> seen := Some (Cohttp.Request.headers req) | None -> ());
    (match on_request with
     | Some f -> f ()
     | None -> ());
    (match clock with
     | Some clk when delay_sec > 0.0 -> Eio.Time.sleep clk delay_sec
     | _ -> ());
    let headers = Option.map Cohttp.Header.of_list response_headers in
    Cohttp_eio.Server.respond_string ?headers ~status ~body:response_body ()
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

(* ── Helper: make Provider_config ────────────────────── *)

let make_config
      ?(kind = Provider_config.Anthropic)
      ?(request_path = "/v1/messages")
      base_url
  =
  Provider_config.make
    ~kind
    ~model_id:"test-model"
    ~base_url
    ~request_path
    ~temperature:0.0
    ~max_tokens:100
    ()
;;

let make_openai_config base_url =
  Provider_config.make
    ~kind:Provider_config.OpenAI_compat
    ~model_id:"gpt-4"
    ~base_url
    ~request_path:"/v1/chat/completions"
    ~temperature:0.0
    ~max_tokens:100
    ()
;;

let make_kimi_config ?request_path base_url =
  Provider_config.make
    ~kind:Provider_config.Kimi
    ~model_id:"kimi-for-coding"
    ~base_url
    ?request_path
    ~system_prompt:"Kimi system"
    ~temperature:0.0
    ~max_tokens:100
    ()
;;

let messages = [ Types.user_msg "hello" ]


let mock_transport_response text =
  { Types.id = "transport-response"
  ; model = "transport-model"
  ; unreadable_tool_uses = []
  ; stop_reason = Types.EndTurn
  ; content = [ Types.Text text ]
  ; usage = None
  ; telemetry = None
  }
;;

let make_transport response : Llm_transport.t =
  Llm_provider.Llm_transport.custom ({ complete_sync = (fun _ -> { Llm_transport.response; latency_ms = Some 7 })
  ; complete_stream = (fun ?on_telemetry:_ ~on_event:_ _ -> response)
  })
;;

let check_typed_empty_completion expected = function
  | Error
      (Http_client.ProviderFailure
         { kind = Http_client.Empty_completion { stop_reason }; _ }) ->
    check bool "typed stop reason" true (stop_reason = expected)
  | Ok _ -> fail "expected empty completion error, got Ok"
  | Error _ -> fail "expected typed empty completion provider failure"
;;

let check_content_free_terminal expected = function
  | Ok (response : Types.api_response) ->
    check bool "typed terminal reason" true (response.stop_reason = expected);
    check int "no answer content invented" 0 (List.length response.content)
  | Error _ -> fail "completion boundary erased authoritative terminal state"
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
    match (Complete.complete ~sw ~net:env#net ~config ~messages ()).Llm_provider.Completion_outcome.result with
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
      (Complete.complete ~sw ~net:env#net ~config:(make_config url) ~messages ()).Llm_provider.Completion_outcome.result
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

let test_complete_stream_http_rejects_typed_empty_completion () =
  let run expected wire_stop_reason =
    Eio_main.run
    @@ fun env ->
    try
      Eio.Switch.run
      @@ fun sw ->
      let url =
        start_mock_server ~sw ~net:env#net (anthropic_empty_sse wire_stop_reason)
      in
      (Complete.complete_stream
        ~sw
        ~net:env#net
        ~config:(make_config url)
        ~messages
        ~on_event:(fun _ -> ())
        ()).Llm_provider.Completion_outcome.result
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
      (Complete.complete ~sw ~net:env#net ~config:(make_config url) ~messages ()).Llm_provider.Completion_outcome.result
      |> check_content_free_terminal expected;
      Eio.Switch.fail sw Exit
    with Exit -> ())
    [ Types.Refusal, "refusal"; Types.MaxTokens, "max_tokens"
    ; Types.ContentFilter, "content_filter"
    ; Types.RepetitionTruncation, "repetition_truncation" ]
;;

let test_complete_stream_http_preserves_content_free_terminal () =
  List.iter (fun (expected, wire_stop_reason) ->
    Eio_main.run @@ fun env ->
    try Eio.Switch.run @@ fun sw ->
      let url = start_mock_server ~sw ~net:env#net
          (anthropic_empty_sse wire_stop_reason) in
      (Complete.complete_stream ~sw ~net:env#net ~config:(make_config url)
        ~messages ~on_event:(fun _ -> ()) ()).Llm_provider.Completion_outcome.result
      |> check_content_free_terminal expected;
      Eio.Switch.fail sw Exit
    with Exit -> ())
    [ Types.Refusal, "refusal"; Types.MaxTokens, "max_tokens"
    ; Types.ContentFilter, "content_filter"
    ; Types.RepetitionTruncation, "repetition_truncation" ]
;;

(* llama-server (OpenAI-compat SSE) attaches a [timings] object — including
   [cache_n], the KV-cache-reused prompt tokens — to the final chunk without
   opt-in. The stream path must land it in response telemetry and emit
   [Prefill_complete], exactly like the Ollama NDJSON done line does. *)
let openai_sse_with_llama_timings =
  "data: \
   {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"pong\"},\"finish_reason\":null}],\"id\":\"c-t\",\"model\":\"qwen3.8-27b\",\"object\":\"chat.completion.chunk\"}\n\n\
   data: \
   {\"choices\":[{\"finish_reason\":\"stop\",\"index\":0,\"delta\":{}}],\"id\":\"c-t\",\"model\":\"qwen3.8-27b\",\"object\":\"chat.completion.chunk\",\"timings\":{\"cache_n\":1741,\"prompt_n\":26,\"prompt_ms\":709.5,\"predicted_n\":2,\"predicted_ms\":122.7,\"predicted_per_second\":16.3}}\n\n\
   data: [DONE]\n\n"
;;

let test_complete_stream_openai_captures_llama_server_timings () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let url = start_mock_server ~sw ~net:env#net openai_sse_with_llama_timings in
    let prefill = ref None in
    let events = ref [] in
    let result =
      (Complete.complete_stream
        ~sw
        ~net:env#net
        ~config:(make_openai_config url)
        ~messages
        ~on_telemetry:(fun evt ->
          match evt with
          | Telemetry_event.Prefill_complete { prompt_eval_tokens; cache_hit; _ } ->
            prefill := Some (prompt_eval_tokens, cache_hit)
          | _ -> ())
        ~on_event:(fun event -> events := event :: !events)
        ()).Llm_provider.Completion_outcome.result
    in
    (match result with
     | Ok resp ->
       check string "streamed reported id" "c-t" resp.id;
       check string "streamed reported model" "qwen3.8-27b" resp.model;
       (match List.rev !events with
        | Types.Connected :: Types.MessageStart {id="c-t";model="qwen3.8-27b";usage=None}
            :: Types.ContentBlockStart {content_type="text";_} :: _ -> ()
        | _ -> Alcotest.fail "HTTP stream must publish its reported prelude before content");
       check int "one HTTP response prelude" 1
         (List.length (List.filter (function Types.MessageStart _ -> true | _ -> false) !events));
       (match resp.telemetry with
        | Some { timings = Some t; _ } ->
          check (option int) "cache_n" (Some 1741) t.cache_n;
          check (option int) "prompt_n" (Some 26) t.prompt_n;
          check (option int) "predicted_n" (Some 2) t.predicted_n
        | Some { timings = None; _ } | None ->
          Alcotest.fail "expected stream timings in response telemetry");
       (match !prefill with
        | Some (prompt_eval_tokens, cache_hit) ->
          check int "prefill tokens" 26 prompt_eval_tokens;
          check (option bool) "cache_hit" (Some true) cache_hit
        | None -> Alcotest.fail "expected Prefill_complete telemetry");
       check
         bool
         "timings-only stream does not fabricate api_usage"
         true
         (Option.is_none resp.usage)
     | Error err ->
       Alcotest.fail
         (Printf.sprintf
            "expected Ok, got %s"
            (match err with
             | Http_client.NetworkError { message; _ }
             | Http_client.Connect_failed { message; _ }
             | Http_client.TimeoutError { message; _ } -> message
             | Http_client.HttpError { code; _ } -> Printf.sprintf "HTTP %d" code
             | Http_client.AcceptRejected { reason } -> reason
             | Http_client.ProviderTerminal { message; _ } -> message
             | Http_client.ProviderFailure { message; _ } -> message)));
    Eio.Switch.fail sw Exit
  with
  | Exit -> ()
;;

(* llama-server split-chunk SSE: timings.cache_n arrives on the finish_reason
   chunk while usage (without prompt_tokens_details) arrives on the final
   choices:[] chunk. Complete_stream must backfill both usage.cache_read_input_tokens
   and telemetry.reported_cache_read_input_tokens when 0 <= cache_n <= input_tokens. *)
let openai_sse_with_split_llama_timings_and_usage =
  "data: \
   {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"pong\"},\"finish_reason\":null}],\"id\":\"c-ts\",\"model\":\"qwen3.8-27b\",\"object\":\"chat.completion.chunk\"}\n\n\
   data: \
   {\"choices\":[{\"finish_reason\":\"stop\",\"index\":0,\"delta\":{}}],\"id\":\"c-ts\",\"model\":\"qwen3.8-27b\",\"object\":\"chat.completion.chunk\",\"timings\":{\"cache_n\":1741,\"prompt_n\":26,\"prompt_ms\":709.5,\"predicted_n\":2,\"predicted_ms\":122.7,\"predicted_per_second\":16.3}}\n\n\
   data: \
   {\"choices\":[],\"id\":\"c-ts\",\"model\":\"qwen3.8-27b\",\"object\":\"chat.completion.chunk\",\"usage\":{\"prompt_tokens\":1767,\"completion_tokens\":2,\"total_tokens\":1769}}\n\n\
   data: [DONE]\n\n"
;;

let test_complete_stream_openai_backfills_llama_timings_cache_n_on_split_chunks () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let url =
      start_mock_server ~sw ~net:env#net openai_sse_with_split_llama_timings_and_usage
    in
    let result =
      (Complete.complete_stream
         ~sw
         ~net:env#net
         ~config:(make_openai_config url)
         ~messages
         ~on_event:(fun _ -> ())
         ()).Llm_provider.Completion_outcome.result
    in
    (match result with
     | Ok resp ->
       (match resp.usage with
        | Some u ->
          check int "split-chunk input_tokens" 1767 u.input_tokens;
          check int "split-chunk cache_read backfilled from timings.cache_n" 1741
            u.cache_read_input_tokens
        | None -> Alcotest.fail "expected usage on split-chunk stream");
       check (option int) "split-chunk reported_cache_read_input_tokens" (Some 1741)
         (Types.reported_cache_read_input_tokens resp)
     | Error _ -> Alcotest.fail "expected Ok split-chunk llama stream");
    Eio.Switch.fail sw Exit
  with
  | Exit -> ()
;;

(* ── complete: HTTP error ────────────────────────────── *)

let test_complete_http_error () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let url =
      start_mock_server ~sw ~net:env#net ~status:`Bad_request "bad request body"
    in
    let config = make_config url in
    match (Complete.complete ~sw ~net:env#net ~config ~messages ()).Llm_provider.Completion_outcome.result with
    | Ok _ -> fail "expected Error"
    | Error (Http_client.HttpError { code; _ }) ->
      check int "status 400" 400 code;
      Eio.Switch.fail sw Exit
    | Error _ -> fail "expected HttpError"
  with
  | Exit -> ()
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
         ~sw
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
         Agent_core_sha256.(to_hex (digest_string body))
         observation.body_sha256
     | None, _ -> fail "mock server did not capture the request body"
     | Some _, _ -> fail "request observer was not invoked exactly once");
    Eio.Switch.fail sw Exit
  with
  | Exit -> ()
;;

let test_complete_invalid_uri_rejects_before_wire_observation () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let observed_request_count = ref 0 in
  let request_wire_observer _observation =
    incr observed_request_count;
    Ok ()
  in
  match
    (Complete.complete
      ~sw
      ~net:env#net
      ~request_wire_observer
      ~config:(make_config "http://")
      ~messages
      ()).Llm_provider.Completion_outcome.result
  with
  | Error (Http_client.NetworkError { kind = Http_client.Unknown; _ }) ->
    check int "invalid URI produces no wire observation" 0 !observed_request_count
  | Ok _ -> fail "invalid URI reached provider dispatch"
  | Error _ -> fail "invalid URI returned the wrong typed error"
;;

let test_complete_stream_final_wire_injection_grows_the_body () =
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
        "must not arrive"
    in
    let unlimited = make_openai_config base_url in
    let pre_injection_bytes =
      match
        Complete_common.serialize_http_request
          ~stream:true
          ~config:unlimited
          ~messages
          ~tools:[]
      with
      | Error _ -> fail "fixture serialization failed"
      | Ok serialized -> String.length serialized.Complete_common.body
    in
    let final_bytes =
      match
        Complete.inspect_serialized_request ~stream:true ~config:unlimited ~messages ()
      with
      | Error _ -> fail "final request inspection failed"
      | Ok observation -> observation.Request_wire_observer.body_bytes
    in
    check
      bool
      "stream injection grows the final body"
      true
      (final_bytes > pre_injection_bytes);
    check int "no HTTP dispatch" 0 !request_count;
    Eio.Switch.fail sw Exit
  with
  | Exit -> ()
;;

let test_complete_http_empty_error_body_has_context () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let url = start_mock_server ~sw ~net:env#net ~status:`Not_found "" in
    let config =
      Provider_config.make
        ~kind:Provider_config.Anthropic
        ~model_id:"test-model"
        ~base_url:url
        ~request_path:"/v1/messages?api_key=secret"
        ~temperature:0.0
        ~max_tokens:100
        ()
    in
    match (Complete.complete ~sw ~net:env#net ~config ~messages ()).Llm_provider.Completion_outcome.result with
    | Ok _ -> fail "expected Error"
    | Error (Http_client.HttpError { code; body = Http_client.Received body; _ }) ->
      check int "status 404" 404 code;
      check
        string
        "diagnostic body"
        (Printf.sprintf
           "empty HTTP 404 response from provider=anthropic model=test-model base_url=%s \
            request_path=/v1/messages url=%s/v1/messages"
           url
           url)
        body;
      Eio.Switch.fail sw Exit
    | Error _ -> fail "expected HttpError"
  with
  | Exit -> ()
;;

(* ── complete: GLM refusal read by its documented code ── *)

(* The body Z.AI's coding endpoint sent with HTTP 429 when the 5-hour usage
   window was spent (system log, 2026-10-30 to 2026-11-06; the reset time is
   the test's). Only [code] is read; the prose carries the reset. *)
let glm_refusal_body code =
  Printf.sprintf
    {|{"error":{"code":"%s","message":"Usage limit reached for 5 hour. Your limit will reset at 2026-11-06 14:20:44"}}|}
    code
;;

type completion_seam =
  | Sync_seam
  | Stream_seam

let glm_config base_url =
  Provider_config.make
    ~kind:Provider_config.Glm
    ~model_id:"glm-5.1"
    ~base_url
    ~request_path:"/chat/completions"
    ~temperature:0.0
    ~max_tokens:100
    ()
;;

(* What one refusal answered with [status] and [body] becomes on [seam]. *)
let refusal_on
      ?(config_of = glm_config)
      ?(status = `Too_many_requests)
      ?response_headers
      ~seam
      body
  =
  Eio_main.run
  @@ fun env ->
  let seen = ref "no answer" in
  (try
     Eio.Switch.run
     @@ fun sw ->
     let url = start_mock_server ~sw ~net:env#net ~status ?response_headers body in
     let config = config_of url in
     let result =
       match seam with
       | Sync_seam ->
         (Complete.complete ~sw ~net:env#net ~config ~messages ()).Completion_outcome.result
       | Stream_seam ->
         (Complete.complete_stream ~sw ~net:env#net ~config ~messages ~on_event:(fun _ -> ()) ())
           .Completion_outcome.result
     in
     seen
     := (match result with
         | Error
             (Http_client.ProviderFailure
                { kind = Http_client.Hard_quota { retry_after = None }; _ }) ->
           "hard quota without a stated reset"
         | Error
             (Http_client.ProviderFailure
                { kind = Http_client.Hard_quota { retry_after = Some seconds }; _ }) ->
           Printf.sprintf "hard quota resting %.0fs" seconds
         | Error
             (Http_client.ProviderFailure { kind = Http_client.Context_overflow _; _ }) ->
           "context overflow"
         | Error (Http_client.HttpError { code; _ }) -> Printf.sprintf "HTTP %d" code
         | Error
             ( Http_client.NetworkError _ | Http_client.Connect_failed _
             | Http_client.TimeoutError _
             | Http_client.AcceptRejected _ | Http_client.ProviderTerminal _
             | Http_client.ProviderFailure _ ) -> "another failure"
         | Ok _ -> "an answer");
     Eio.Switch.fail sw Exit
   with
   | Exit -> ());
  !seen
;;

let both_seams = [ Sync_seam; Stream_seam ]

let seam_label = function
  | Sync_seam -> "sync"
  | Stream_seam -> "stream"
;;

(* 2026-11-06: the sync seam returned GLM's spent 5-hour window (code 1308) as
   an HTTP 429, so MASC rested GLM as a throttle with no stated end and a
   chain whose head rested for days could not wait for GLM's own reset. The
   stream seam did the same for a refusal that arrived before any body. *)
let test_glm_spent_usage_window_is_a_hard_quota_on_both_seams () =
  List.iter
    (fun seam ->
       List.iter
         (fun code ->
            check
              string
              (Printf.sprintf "%s: documented usage-window code %s" (seam_label seam) code)
              "hard quota without a stated reset"
              (refusal_on ~seam (glm_refusal_body code)))
         [ "1308"; "1310"; "1314"; "1316"; "1317"; "1318"; "1319"; "1320"; "1321" ];
       (* A URL and an [@] in the same body: the sync seam's diagnostic copy
          redacts URL userinfo, which can cut across the JSON. The envelope is
          read from the body as sent. *)
       check
         string
         (Printf.sprintf "%s: the envelope is read before redaction" (seam_label seam))
         "hard quota without a stated reset"
         (refusal_on
            ~seam
            {|{"error":{"message":"see https://z.ai","code":"1308"},"x":"a@b"}|}))
    both_seams
;;

(* A refusal that states its wait keeps it after promotion, as the status path
   keeps it for a rate limit. *)
let test_glm_hard_quota_keeps_the_stated_wait () =
  List.iter
    (fun seam ->
       check
         string
         (Printf.sprintf "%s: Retry-After survives the promotion" (seam_label seam))
         "hard quota resting 18000s"
         (refusal_on ~seam ~response_headers:[ "retry-after", "18000" ] (glm_refusal_body "1308")))
    both_seams
;;

(* 1261 is GLM's window refusal, sent as a 400. *)
let test_glm_window_refusal_is_a_context_overflow_on_both_seams () =
  List.iter
    (fun seam ->
       check
         string
         (Printf.sprintf "%s: code 1261" (seam_label seam))
         "context overflow"
         (refusal_on
            ~seam
            ~status:`Bad_request
            {|{"error":{"code":"1261","message":"Prompt exceeds max length"}}|}))
    both_seams
;;

(* A throttle (1302), a code the table does not list, a body without a code,
   and a GLM body answered by a non-GLM codec keep the class the status alone
   gives. *)
let test_glm_throttle_and_unknown_codes_keep_the_status () =
  List.iter
    (fun seam ->
       List.iter
         (fun (label, body) ->
            check
              string
              (Printf.sprintf "%s: %s" (seam_label seam) label)
              "HTTP 429"
              (refusal_on ~seam body))
         [ "code 1302 is a throttle", glm_refusal_body "1302"
         ; "an undocumented code names nothing", glm_refusal_body "1399"
         ; "1304, in neither Z.AI code table, names nothing", glm_refusal_body "1304"
         ; "a body without a code names nothing", {|{"error":{"message":"busy"}}|}
         ; "a bare error string names nothing", {|{"error":"busy"}|}
         ];
       check
         string
         (Printf.sprintf "%s: an OpenAI-compatible codec reads no GLM code" (seam_label seam))
         "HTTP 429"
         (refusal_on ~config_of:make_openai_config ~seam (glm_refusal_body "1308")))
    both_seams
;;

(* The failure one refusal of [status] with [body] ends in on [seam]. *)
let refusal_failure_on ~seam ~status ?response_headers body =
  Eio_main.run
  @@ fun env ->
  let seen = ref None in
  (try
     Eio.Switch.run
     @@ fun sw ->
     let url = start_mock_server ~sw ~net:env#net ~status ?response_headers body in
     let config = make_config url in
     let result =
       match seam with
       | Sync_seam ->
         (Complete.complete ~sw ~net:env#net ~config ~messages ()).Completion_outcome.result
       | Stream_seam ->
         (Complete.complete_stream ~sw ~net:env#net ~config ~messages ~on_event:(fun _ -> ()) ())
           .Completion_outcome.result
     in
     seen
     := (match result with
         | Error failure -> Some failure
         | Ok _ -> None);
     Eio.Switch.fail sw Exit
   with
   | Exit -> ());
  !seen
;;

(* #57370: a CDN in front of the provider answered HTTP 520 with its HTML
   error page, and the page -- markup and the caller's own address -- became
   the failure message. Both seams keep the page's media type and length and
   drop its text. *)
let test_an_html_error_page_is_not_kept_on_both_seams () =
  let caller_address = "203.0.113.7" in
  let page =
    Printf.sprintf
      {|<!DOCTYPE html><html><head><style>.cf-error{color:#404040}</style></head><body><span>Your IP: %s</span></body></html>|}
      caller_address
  in
  List.iter
    (fun seam ->
       let label what = Printf.sprintf "%s: %s" (seam_label seam) what in
       match
         refusal_failure_on
           ~seam
           ~status:(Cohttp.Code.status_of_code 520)
           ~response_headers:[ "content-type", "text/html; charset=UTF-8" ]
           page
       with
       | Some
           (Http_client.HttpError
              { code = 520; body = Http_client.Received_not_json { media_type; bytes }; _ } as
            failure) ->
         check string (label "declared media type") "text/html" media_type;
         check int (label "length of the page") (String.length page) bytes;
         let record = Llm_provider.Error.to_string (Llm_provider.Error.of_http_error failure) in
         check
           bool
           (label "no caller address in the record")
           false
           (Agent_core_strings.contains_substring ~haystack:record ~needle:caller_address);
         check
           bool
           (label "no markup in the record")
           false
           (Agent_core_strings.contains_substring ~haystack:record ~needle:"<")
       | Some
           (Http_client.HttpError
              { body = Http_client.Received _ | Http_client.Not_received_in_window; _ }) ->
         fail (label "the HTML page was kept as the refusal body")
       | Some
           (Http_client.HttpError { code; body = Http_client.Received_not_json _; _ }) ->
         failf "%s: HTTP %d instead of 520" (seam_label seam) code
       | Some
           ( Http_client.NetworkError _ | Http_client.Connect_failed _
           | Http_client.TimeoutError _ | Http_client.AcceptRejected _
           | Http_client.ProviderTerminal _ | Http_client.ProviderFailure _ ) ->
         fail (label "the refusal became another failure")
       | None -> fail (label "an HTML 520 completed"))
    both_seams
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
    match (Complete.complete ~sw ~net:env#net ~config ~messages ()).Llm_provider.Completion_outcome.result with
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
    match (Complete.complete ~sw ~net:env#net ~config ~messages ()).Llm_provider.Completion_outcome.result with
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
    (match (Complete.complete ~sw ~net:env#net ~config ~messages ()).Llm_provider.Completion_outcome.result with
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
        ~sw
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
         | Http_client.NetworkError { message; _ }
         | Http_client.Connect_failed { message; _ }
         | Http_client.TimeoutError { message; _ }
         | Http_client.ProviderTerminal { message; _ }
         | Http_client.ProviderFailure { message; _ } -> message
         | Http_client.HttpError { code; body; _ } ->
           Printf.sprintf "HTTP %d: %s" code (Http_client.refusal_body_text body)
         | Http_client.AcceptRejected { reason } -> reason)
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
    (match (Complete.complete ~sw ~net:env#net ~config ~messages ~trace_context ()).Llm_provider.Completion_outcome.result with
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
    match (Complete.complete ~sw ~net:env#net ~config ~messages ()).Llm_provider.Completion_outcome.result with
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
    match (Complete.complete ~sw ~net:env#net ~clock ~config ~messages ()).Llm_provider.Completion_outcome.result with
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

(* ── complete with cache ─────────────────────────────── *)

let test_complete_cache_store_and_hit () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let received = ref None and requests = ref 0 in
    let url = start_mock_server ~sw ~net:env#net ~capture_body:received
        ~on_request:(fun () -> incr requests) (anthropic_response "cached") in
    let config = make_config url in
    let store : (string, Yojson.Safe.t) Hashtbl.t = Hashtbl.create 4 in
    let cache : Cache.t =
      { get = (fun ~key -> Hashtbl.find_opt store key)
      ; set = (fun ~key ~ttl_sec:_ value -> Hashtbl.replace store key value)
      }
    in
    let first = Complete.complete ~sw ~net:env#net ~config ~messages ~cache () in
    (match first.result with
     | Ok _ -> check bool "stored in cache" true (Hashtbl.length store > 0)
     | Error _ -> fail "expected Ok first call");
    let second = Complete.complete ~sw ~net:env#net ~config ~messages ~cache () in
    (match first.request_provenance, second.request_provenance with
     | Completion_outcome.Serialized sent, Completion_outcome.Cache_reused lookup ->
       check string "cache lookup uses same body digest" sent.body_sha256 lookup.body_sha256;
       check bool "cache lookup preserves exact output decision" true
         (sent.output_token_receipt = lookup.output_token_receipt);
       let body = match !received with Some body -> body
         | None -> fail "cache miss never reached peer" in
       check string "public miss describes actual peer body"
         Agent_core_sha256.(digest_string body |> to_hex) sent.body_sha256
     | (Completion_outcome.Not_serialized | Completion_outcome.Cache_reused _
       | Completion_outcome.External_unobserved | Completion_outcome.Interrupted_unobserved), _
     | Completion_outcome.Serialized _, (Completion_outcome.Not_serialized
       | Completion_outcome.Serialized _ | Completion_outcome.External_unobserved
       | Completion_outcome.Interrupted_unobserved) ->
       fail "cache reuse must be distinct from a dispatched request");
    check int "cache hit made no second HTTP request" 1 !requests;
    match second.result with
    | Ok resp ->
      let text =
        List.filter_map
          (function
            | Llm_provider.Types.Text s -> Some s
            | _ -> None)
          resp.content
        |> String.concat ""
      in
      check string "from cache" "cached" text;
      Eio.Switch.fail sw Exit
    | Error _ -> fail "expected Ok second call"
  with
  | Exit -> ()
;;

let with_response_cache_server ?(response_body = anthropic_response "cached") f =
  Eio_main.run @@ fun env ->
  try
    Eio.Switch.run @@ fun sw ->
    let captured = ref None in
    let bodies = ref [] in
    let url = start_mock_server ~sw ~net:env#net ~capture_body:captured
        ~on_request:(fun () -> bodies := Option.get !captured :: !bodies) response_body in
    let store = Hashtbl.create 4 in
    let cache : Cache.t =
      { get = (fun ~key -> Hashtbl.find_opt store key)
      ; set = (fun ~key ~ttl_sec value ->
          check int "response cache TTL is unchanged" Constants.Cache.default_ttl_sec ttl_sec;
          Hashtbl.replace store key value)
      } in
    f ~sw ~net:env#net ~url ~cache ~bodies;
    Eio.Switch.fail sw Exit
  with Exit -> ()
;;

let test_shared_admission_keeps_http_cache_replay_credential_scoped () =
  with_response_cache_server @@ fun ~sw ~net ~url ~cache ~bodies ->
  let account = match Provider_config.Admission_account.of_string "shared-cache-test" with
    | Ok account -> account
    | Error detail -> fail detail
  in
  let base = make_config url in
  let run key =
    let config = { base with api_key = Secret.of_string key;
                   admission_account = Some account; max_concurrent_requests = Some 1 } in
    let outcome = Complete.complete ~sw ~net ~config ~messages ~cache () in
    (match outcome.result with Ok _ -> () | Error _ -> fail "fixture completion failed");
    match outcome.request_provenance with
    | Completion_outcome.Serialized _ -> false
    | Completion_outcome.Cache_reused _ -> true
    | Completion_outcome.Not_serialized | Completion_outcome.External_unobserved
    | Completion_outcome.Interrupted_unobserved -> fail "expected an HTTP dispatch or a cache hit"
  in
  check (list bool) "each credential reuses its own answer"
    [false; true; false; true; true]
    (List.map run ["key-one"; "key-one"; "key-two"; "key-one"; "key-two"]);
  check int "one HTTP request per credential" 2 (List.length !bodies)
;;

let with_response_cache_catalog f =
  let previous = Llm_provider.Catalog_snapshot.current () in
  Fun.protect ~finally:(fun () ->
    Llm_provider.Catalog_snapshot.publish previous) f
;;

let response_cache_catalog ~ceiling ~replay =
  match Model_catalog.of_toml_string ~source:"response cache projection fixture"
      (Printf.sprintf {|[[models]]
model_id = "response-cache-model"
base = "anthropic"
max_context_tokens = 4096
max_output_tokens = %d
reasoning_replay = "%s"
|} ceiling replay) with
  | Ok catalog -> catalog
  | Error detail -> fail detail
;;

let require_cached_response = function
  | Ok response -> response
  | Error _ -> fail "response-cache completion failed"
;;

let test_response_cache_tracks_catalog_defaults () =
  with_response_cache_catalog @@ fun () ->
  (Llm_provider.Catalog_snapshot.publish (Agent_core_test_deps.admit_catalogs ~models:(Some ((response_cache_catalog ~ceiling:64 ~replay:"preserve_always"))) ~providers:(None)));
  with_response_cache_server @@ fun ~sw ~net ~url ~cache ~bodies ->
  let config = Provider_config.make ~kind:Anthropic ~model_id:"response-cache-model"
      ~base_url:url ~request_path:"/v1/messages" () in
  let run () = (Complete.complete ~sw ~net ~config ~messages ~cache ()).Llm_provider.Completion_outcome.result |> require_cached_response in
  ignore (run ());
  (Llm_provider.Catalog_snapshot.publish (Agent_core_test_deps.admit_catalogs ~models:(Some ((response_cache_catalog ~ceiling:16 ~replay:"preserve_always"))) ~providers:(None)));
  ignore (run ());
  ignore (run ());
  check int "changed resolved body misses; identical body hits" 2 (List.length !bodies);
  let ceilings = List.rev !bodies |> List.map (fun body ->
    Yojson.Safe.Util.(Yojson.Safe.from_string body |> member "max_tokens" |> to_int)) in
  check (list int) "each dispatched body has its own resolved ceiling" [64;16] ceilings
;;

let test_response_cache_tracks_reasoning_source_projection () =
  with_response_cache_catalog @@ fun () ->
  (Llm_provider.Catalog_snapshot.publish (Agent_core_test_deps.admit_catalogs ~models:(Some ((response_cache_catalog ~ceiling:64 ~replay:"preserve_always"))) ~providers:(None)));
  with_response_cache_server @@ fun ~sw ~net ~url ~cache ~bodies ->
  let config = Provider_config.make ~kind:Anthropic ~model_id:"response-cache-model"
      ~base_url:url ~request_path:"/v1/messages" ~max_tokens:64 () in
  let source = Reasoning_dialect.reasoning_source_for_provider_config config |> Result.get_ok in
  let foreign = Reasoning_dialect.reasoning_source_for_provider_config
      { config with model_id = "foreign-model" } |> Result.get_ok in
  let prior_content =
    [ Types.Thinking { signature = Some "opaque-signed-history"; content = "prior reasoning" }
    ; Types.Text "prior answer" ] in
  (* The producing request had no earlier history, so the digest the record
     side stamps is the one over an empty message list. The foreign case keeps
     it, so only the reasoning source differs between the two histories. *)
  let prefix_metadata =
    match
      Backend_anthropic.transmitted_reasoning_prefix
        ~config ~messages:[] ~tools:[] ~response_content:prior_content ()
    with
    | Some prefix -> Types.Reasoning_prefix.metadata prefix
    | None -> fail "the producing request records no reasoning prefix"
  in
  let history metadata : Types.message list =
    [ { (Types.assistant_msg "prior answer") with metadata; content = prior_content }
    ; Types.user_msg "continue" ] in
  let matching = history (Types.Reasoning_source.metadata source @ prefix_metadata) in
  let mismatching = history (Types.Reasoning_source.metadata foreign @ prefix_metadata) in
  check bool "canonical content alone cannot distinguish source" true
    (List.map Api_common.message_to_json matching = List.map Api_common.message_to_json mismatching);
  let run messages = (Complete.complete ~sw ~net ~config ~messages ~cache ()).Llm_provider.Completion_outcome.result |> require_cached_response in
  ignore (run matching);
  ignore (run mismatching);
  ignore (run (history []));
  ignore (run matching);
  check int "source changes miss; identical projected bodies hit" 2 (List.length !bodies);
  let has_thinking body =
    let open Yojson.Safe.Util in
    Yojson.Safe.from_string body |> member "messages" |> to_list
    |> List.exists (fun message -> message |> member "content" |> to_list
       |> List.exists (fun block -> member "type" block = `String "thinking")) in
  check (list bool) "matching source keeps signed history; foreign or absent source strips it"
    [true;false] (List.rev_map has_thinking !bodies)
;;

let test_response_cache_does_not_restamp_cached_reasoning () =
  with_response_cache_catalog @@ fun () ->
  (Llm_provider.Catalog_snapshot.publish (Agent_core_test_deps.admit_catalogs ~models:(Some ((response_cache_catalog ~ceiling:64 ~replay:"preserve_always"))) ~providers:(None)));
  let response_body = {|{"id":"cached-reasoning","type":"message","role":"assistant","model":"response-cache-model","content":[{"type":"thinking","thinking":"original reasoning","signature":"original-signature"},{"type":"text","text":"answer"}],"stop_reason":"end_turn","usage":{"input_tokens":10,"output_tokens":5}}|} in
  with_response_cache_server ~response_body @@ fun ~sw ~net ~url ~cache ~bodies ->
  let config = Provider_config.make ~kind:Anthropic ~model_id:"response-cache-model"
      ~base_url:url ~request_path:"/v1/messages" ~max_tokens:64 () in
  let run () = (Complete.complete ~sw ~net ~config ~messages ~cache ()).Llm_provider.Completion_outcome.result |> require_cached_response in
  let original = run () in
  (Llm_provider.Catalog_snapshot.publish (Agent_core_test_deps.admit_catalogs ~models:(Some ((response_cache_catalog ~ceiling:64 ~replay:"no_replay"))) ~providers:(None)));
  let current_source = Reasoning_dialect.reasoning_source_for_provider_config config |> Result.get_ok in
  let cached = run () in
  check int "unchanged effective body reuses the stored response" 1 (List.length !bodies);
  check bool "cached signed content is unchanged" true (cached.content = original.content);
  (* A hit replays the original call's telemetry, including its reasoning
     source, but not the three latency figures: they describe a network round
     trip this call never made (#42728). *)
  let without_latency (t : Types.inference_telemetry) =
    { t with request_latency_ms = None; ttfrc_ms = None; prefill_ms = None } in
  check bool "the stored call measured a network latency" true
    (match original.telemetry with
     | Some t -> Option.is_some t.request_latency_ms
     | None -> false);
  check bool "a hit carries no latency of its own" true
    (match cached.telemetry with
     | Some t -> t = without_latency t
     | None -> false);
  check bool "cache retains original telemetry apart from latency" true
    (cached.telemetry = Option.map without_latency original.telemetry);
  let original_source = Option.bind original.telemetry (fun telemetry -> telemetry.reasoning_source)
      |> Option.get in
  check bool "fixture changed the current source" false
    (Types.Reasoning_source.equal original_source current_source);
  let assistant = match Types.assistant_message_of_response cached with
    | Ok message -> message
    | Error error -> fail (Types.show_assistant_message_error error) in
  match Types.Reasoning_source.classify assistant.metadata with
  | Present actual -> check bool "cached reasoning keeps its original source" true
      (Types.Reasoning_source.equal original_source actual)
  | Absent | Invalid | Duplicate -> fail "cached reasoning lost its original source"
;;

let test_response_cache_reuses_admitted_body_without_dispatch_on_hit () =
  with_response_cache_catalog @@ fun () ->
  (Llm_provider.Catalog_snapshot.publish (Agent_core_test_deps.admit_catalogs ~models:(Some ((response_cache_catalog ~ceiling:64 ~replay:"preserve_always"))) ~providers:(None)));
  with_response_cache_server @@ fun ~sw ~net ~url ~cache ~bodies ->
  let config = Provider_config.make ~kind:Anthropic ~model_id:"response-cache-model"
      ~base_url:url ~request_path:"/v1/messages" () in
  let serialized = Complete.prepare_request ~config ~messages ()
      |> Complete.admit_request_body ~stream:false |> Result.get_ok in
  (Llm_provider.Catalog_snapshot.publish (Agent_core_test_deps.admit_catalogs ~models:(Some ((response_cache_catalog ~ceiling:16 ~replay:"no_replay"))) ~providers:(None)));
  let observations = ref [] in
  let observer observation = observations := observation :: !observations; Ok () in
  let run () = (Complete.complete_serialized ~sw ~net serialized ~cache
      ~request_wire_observer:observer ()).Llm_provider.Completion_outcome.result |> require_cached_response in
  ignore (run ());
  ignore (run ());
  check int "admitted body cache hit does not dispatch" 1 (List.length !bodies);
  check int "admitted body cache hit does not emit a dispatch observation" 1 (List.length !observations);
  let body = List.hd !bodies in
  check int "dispatch reuses the previously admitted 64-token body" 64
    Yojson.Safe.Util.(Yojson.Safe.from_string body |> member "max_tokens" |> to_int);
  let observation = List.hd !observations in
  let observed = Request_wire_observer.observation ~capture_id:None ~provider:observation.provider
      ~model:observation.model ~http_codec:observation.http_codec ~stream:false ~body in
  check string "dispatch evidence matches the cached body" observed.body_sha256 observation.body_sha256
;;

(* ── complete with metrics ───────────────────────────── *)

let test_complete_metrics () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let url = start_mock_server ~sw ~net:env#net (anthropic_response "metrics test") in
    let config = make_config url in
    let hit_count = ref 0 in
    let miss_count = ref 0 in
    let start_count = ref 0 in
    let end_count = ref 0 in
    let status_calls = ref [] in
    let metrics : Metrics.t =
      { Metrics.noop with
        on_cache_hit = (fun ~model_id:_ -> incr hit_count)
      ; on_cache_miss = (fun ~model_id:_ -> incr miss_count)
      ; on_request_start = (fun ~provider:_ ~model_id:_ -> incr start_count)
      ; on_request_end = (fun ~provider:_ ~model_id:_ ~latency_ms:_ -> incr end_count)
      ; on_error = (fun ~provider:_ ~model_id:_ ~message:_ ~reason:_ -> ())
      ; on_http_status =
          (fun ~provider ~model_id ~status ->
            status_calls := (provider, model_id, status) :: !status_calls)
      }
    in
    (* No cache provided → on_cache_miss not called *)
    match (Complete.complete ~sw ~net:env#net ~config ~messages ~metrics ()).Llm_provider.Completion_outcome.result with
    | Ok _ ->
      check int "no cache = no miss" 0 !miss_count;
      check int "start" 1 !start_count;
      check int "end" 1 !end_count;
      check int "no hit" 0 !hit_count;
      (* on_http_status fired once with the actual 200 code *)
      check int "status callback count" 1 (List.length !status_calls);
      (match !status_calls with
       | [ (_, _, code) ] -> check int "status code" 200 code
       | _ -> fail "expected exactly one status call");
      Eio.Switch.fail sw Exit
    | Error _ -> fail "expected Ok"
  with
  | Exit -> ()
;;

let test_complete_tool_call_metrics () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let url = start_mock_server ~sw ~net:env#net (ollama_tool_call_response ()) in
    let config =
      Provider_config.make
        ~kind:Provider_config.Ollama
        ~model_id:"qwen3:8b"
        ~base_url:url
        ~request_path:"/api/chat"
        ~temperature:0.0
        ~max_tokens:100
        ()
    in
    let tool_calls = ref [] in
    let metrics : Metrics.t =
      { Metrics.noop with
        on_tool_calls =
          (fun ~provider ~model_id ~count ->
            tool_calls := (provider, model_id, count) :: !tool_calls)
      }
    in
    match (Complete.complete ~sw ~net:env#net ~config ~messages ~metrics ()).Llm_provider.Completion_outcome.result with
    | Ok resp ->
      check bool "stop tool use" true (resp.stop_reason = Types.StopToolUse);
      (match !tool_calls with
       | [ (provider, model_id, count) ] ->
         check string "provider" "ollama" provider;
         check string "model" "qwen3:8b" model_id;
         check int "tool call count" 2 count
       | _ -> fail "expected one tool-call metric");
      Eio.Switch.fail sw Exit
    | Error _ -> fail "expected Ok"
  with
  | Exit -> ()
;;

(* ── complete: 401 non-retryable ─────────────────────── *)

let test_complete_non_retryable () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let url = start_mock_server ~sw ~net:env#net ~status:`Unauthorized "unauthorized" in
    let config = make_config url in
    match (Complete.complete ~sw ~net:env#net ~config ~messages ()).Llm_provider.Completion_outcome.result with
    | Ok _ -> fail "expected Error"
    | Error (Http_client.HttpError { code; _ }) ->
      check int "401" 401 code;
      Eio.Switch.fail sw Exit
    | Error _ -> fail "expected HttpError"
  with
  | Exit -> ()
;;

(* ── complete: error metrics ─────────────────────────── *)

let test_complete_error_metrics () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let url = start_mock_server ~sw ~net:env#net ~status:`Bad_request "bad" in
    let config = make_config url in
    let error_count = ref 0 in
    let status_calls = ref [] in
    let metrics : Metrics.t =
      { Metrics.noop with
        on_cache_hit = (fun ~model_id:_ -> ())
      ; on_cache_miss = (fun ~model_id:_ -> ())
      ; on_request_start = (fun ~provider:_ ~model_id:_ -> ())
      ; on_request_end = (fun ~provider:_ ~model_id:_ ~latency_ms:_ -> ())
      ; on_error = (fun ~provider:_ ~model_id:_ ~message:_ ~reason:_ -> incr error_count)
      ; on_http_status =
          (fun ~provider ~model_id ~status ->
            status_calls := (provider, model_id, status) :: !status_calls)
      }
    in
    match (Complete.complete ~sw ~net:env#net ~config ~messages ~metrics ()).Llm_provider.Completion_outcome.result with
    | Ok _ -> fail "expected Error"
    | Error _ ->
      check int "error callback" 1 !error_count;
      (* 400 HTTP response must also emit on_http_status before error fires *)
      check int "status callback count" 1 (List.length !status_calls);
      (match !status_calls with
       | [ (_, _, 400) ] -> ()
       | [ (_, _, code) ] -> fail (Printf.sprintf "expected 400, got %d" code)
       | _ -> fail "expected exactly one status call");
      Eio.Switch.fail sw Exit
  with
  | Exit -> ()
;;

let test_complete_stream_http_error_metrics_uses_fallback () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let url = start_mock_server ~sw ~net:env#net ~status:`Bad_request "bad stream" in
    let config = make_config url in
    let status_calls = ref [] in
    let metrics : Metrics.t =
      { Metrics.noop with
        on_http_status =
          (fun ~provider ~model_id ~status ->
            status_calls := (provider, model_id, status) :: !status_calls)
      }
    in
    (match
       Complete_stream.complete_stream_http
         ~sw
         ~net:env#net
         ~metrics
         ~config
         ~messages
         ~tools:[]
         ~on_event:(fun _ -> ())
         ()
       |> fun outcome -> outcome.Completion_outcome.result
     with
     | Error (Http_client.HttpError { code = 400; _ }) -> ()
     | Error _ -> fail "expected streaming HTTP 400"
     | Ok _ -> fail "expected streaming HTTP error");
    (match !status_calls with
     | [ ("anthropic", "test-model", 400) ] -> ()
     | [ (_, _, status) ] -> fail (Printf.sprintf "expected 400, got %d" status)
     | _ -> fail "expected exactly one direct streaming status call");
    Eio.Switch.fail sw Exit
  with
  | Exit -> ()
;;

let test_sync_observed_status ~injected () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let run status body expected_code succeeds =
      let url = start_mock_server ~sw ~net:env#net ~status body in
      let config = make_config url in
      let transport =
        if injected then Some (Complete.make_http_transport ~sw ~net:env#net ()) else None
      in
      let calls = ref [] in
      let metrics : Metrics.t =
        { Metrics.noop with
          on_http_status = (fun ~provider ~model_id ~status ->
            calls := (provider, model_id, status) :: !calls)
        }
      in
      let outcome = Complete.complete ~sw ~net:env#net ?transport ~config ~messages ~metrics () in
      check bool "provider result" succeeds (Result.is_ok outcome.result);
      check
        (list (triple string string int))
        "one observed response, including parse failure"
        [ "anthropic", config.model_id, expected_code ]
        !calls
    in
    run `Created (anthropic_response "created") 201 true;
    run `OK "{" 200 false;
    run `Too_many_requests "busy" 429 false;
    Eio.Switch.fail sw Exit
  with
  | Exit -> ()
;;

let test_sync_status_after_admission ~injected () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let clock = Eio_mock.Clock.make () in
    let url = start_mock_server ~sw ~net:env#net ~status:`Created (anthropic_response "ok") in
    let config = { (make_config url) with max_concurrent_requests = Some 1 } in
    let transport =
      if injected then Some (Complete.make_http_transport ~sw ~net:env#net ~clock ()) else None
    in
    let active = ref [] in
    let metrics : Metrics.t =
      { Metrics.noop with
        on_http_status = (fun ~provider:_ ~model_id:_ ~status ->
          let snapshot = Option.get (Provider_admission.snapshot_for ~config) in
          active := (status, snapshot.active) :: !active;
          Eio.Fiber.fork ~sw (fun () ->
            Eio.Fiber.yield ();
            Eio_mock.Clock.set_time clock 1.;
            Eio.Fiber.yield ();
            Eio_mock.Clock.set_time clock 2.);
          Eio.Time.sleep clock 2.)
      }
    in
    let outcome =
      Complete.complete ~sw ~net:env#net ~clock ~config ~messages ?transport
        ~metrics ~body_timeout_s:1. ~call_timeout_s:1. ()
    in
    check bool "delayed exporter preserves completion" true (Result.is_ok outcome.result);
    check (list (pair int int)) "permit released before delivery" [ 201, 0 ] !active;
    Eio.Switch.fail sw Exit
  with Exit -> ()
;;

let test_stream_admission_starts_with_wait () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let clock = Eio_mock.Clock.make () in
  let config =
    { (make_openai_config "http://stream-admission.test") with
      max_concurrent_requests = Some 1 }
  in
  let metrics : Metrics.t =
    { Metrics.noop with
      on_request_start = (fun ~provider:_ ~model_id:_ -> Eio_mock.Clock.set_time clock 2.) }
  in
  let transport = make_transport (Ok (mock_transport_response "immediate")) in
  let outcome =
    Complete.complete_stream ~sw ~net:env#net ~clock ~transport ~config ~messages
      ~metrics ~on_event:ignore ~admission_timeout_s:1. ()
  in
  check bool "a free permit has no queue delay" true (Result.is_ok outcome.result)
;;

let test_custom_transport_explicit_status () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let config = make_openai_config "http://unused.test" in
  let statuses = ref [] in
  let metrics : Metrics.t =
    { Metrics.noop with
      on_http_status = (fun ~provider:_ ~model_id:_ ~status ->
        statuses := status :: !statuses;
        if status = 429 then failwith "export unavailable")
    }
  in
  let transport = make_transport (Ok (mock_transport_response "custom")) in
  let transport : Llm_transport.t =
    { transport with invoke_sync = (fun request ->
        Option.iter
          (fun emit ->
             emit ~provider:"openai_compat" ~model_id:config.model_id ~status:429;
             emit ~provider:"openai_compat" ~model_id:config.model_id ~status:202)
          request.observe_http_status;
        transport.invoke_sync request)
    }
  in
  let outcome = Complete.complete ~sw ~net:env#net ~transport ~config ~messages ~metrics () in
  check bool "custom completion succeeds" true (Result.is_ok outcome.result);
  check (list int) "only reported statuses, in order" [ 429; 202 ] (List.rev !statuses)
;;

(* ── Global metrics registry ──────────────────────────── *)

let test_metrics_global_callbacks () =
  let previous = Metrics.get_global () in
  previous.on_cache_hit ~model_id:"m";
  previous.on_request_end ~provider:"openai" ~model_id:"m" ~latency_ms:(Some 1);
  previous.on_http_status ~provider:"ollama" ~model_id:"m" ~status:200;
  let statuses = ref [] in
  let custom : Metrics.t =
    { Metrics.noop with
      on_http_status = (fun ~provider ~model_id ~status ->
        statuses := (provider, model_id, status) :: !statuses)
    }
  in
  Fun.protect ~finally:(fun () -> Metrics.set_global previous) (fun () ->
    Metrics.set_global custom;
    let active = Metrics.get_global () in
    active.on_http_status ~provider:"ollama" ~model_id:"m" ~status:429;
    active.on_http_status ~provider:"glm" ~model_id:"m" ~status:429;
    active.on_http_status ~provider:"glm" ~model_id:"other-model" ~status:200;
    check (list (triple string string int)) "callbacks reach the registered sink in order"
      [ "ollama", "m", 429; "glm", "m", 429; "glm", "other-model", 200 ]
      (List.rev !statuses))
;;

let test_metrics_global_used_when_no_per_call_metrics () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let url =
      start_mock_server ~sw ~net:env#net (anthropic_response "global metrics test")
    in
    let config = make_config url in
    let status_calls = ref [] in
    let previous = Metrics.get_global () in
    let bridge : Metrics.t =
      { Metrics.noop with
        on_http_status =
          (fun ~provider ~model_id ~status ->
            status_calls := (provider, model_id, status) :: !status_calls)
      }
    in
    Metrics.set_global bridge;
    Fun.protect
      ~finally:(fun () -> Metrics.set_global previous)
      (fun () ->
         (* Deliberately do NOT pass ~metrics — global should take effect. *)
         match (Complete.complete ~sw ~net:env#net ~config ~messages ()).Llm_provider.Completion_outcome.result with
         | Ok _ ->
           check int "global on_http_status fired once" 1 (List.length !status_calls);
           Eio.Switch.fail sw Exit
         | Error _ -> fail "expected Ok")
  with
  | Exit -> ()
;;

(* ── complete_stream: SSE ─────────────────────────────── *)

let anthropic_sse_response text =
  Printf.sprintf
    "event: message_start\n\
     data: \
     {\"type\":\"message_start\",\"message\":{\"id\":\"msg-1\",\"type\":\"message\",\"role\":\"assistant\",\"model\":\"mock\",\"content\":[],\"stop_reason\":null,\"usage\":{\"input_tokens\":10,\"output_tokens\":0,\"cache_creation_input_tokens\":0,\"cache_read_input_tokens\":0}}}\n\n\
     event: content_block_start\n\
     data: \
     {\"type\":\"content_block_start\",\"index\":0,\"content_block\":{\"type\":\"text\",\"text\":\"\"}}\n\n\
     event: content_block_delta\n\
     data: \
     {\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"text_delta\",\"text\":\"%s\"}}\n\n\
     event: content_block_stop\n\
     data: {\"type\":\"content_block_stop\",\"index\":0}\n\n\
     event: message_delta\n\
     data: \
     {\"type\":\"message_delta\",\"delta\":{\"stop_reason\":\"end_turn\"},\"usage\":{\"output_tokens\":5}}\n\n\
     event: message_stop\n\
     data: {\"type\":\"message_stop\"}\n\n"
    text
;;

let anthropic_sse_thinking_signature_tool_response =
  "event: message_start\n\
   data: \
   {\"type\":\"message_start\",\"message\":{\"id\":\"msg-1\",\"type\":\"message\",\"role\":\"assistant\",\"model\":\"mock\",\"content\":[],\"stop_reason\":null,\"usage\":{\"input_tokens\":10,\"output_tokens\":0,\"cache_creation_input_tokens\":0,\"cache_read_input_tokens\":0}}}\n\n\
   event: content_block_start\n\
   data: \
   {\"type\":\"content_block_start\",\"index\":0,\"content_block\":{\"type\":\"thinking\",\"thinking\":\"\",\"signature\":\"\"}}\n\n\
   event: content_block_delta\n\
   data: \
   {\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"thinking_delta\",\"thinking\":\"Need \
   a lookup.\"}}\n\n\
   event: content_block_delta\n\
   data: \
   {\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"signature_delta\",\"signature\":\"sig_opaque\"}}\n\n\
   event: content_block_stop\n\
   data: {\"type\":\"content_block_stop\",\"index\":0}\n\n\
   event: content_block_start\n\
   data: \
   {\"type\":\"content_block_start\",\"index\":1,\"content_block\":{\"type\":\"tool_use\",\"id\":\"tu_1\",\"name\":\"lookup\",\"input\":{}}}\n\n\
   event: content_block_delta\n\
   data: \
   {\"type\":\"content_block_delta\",\"index\":1,\"delta\":{\"type\":\"input_json_delta\",\"partial_json\":\"{\\\"q\\\":\\\"weather\\\"}\"}}\n\n\
   event: content_block_stop\n\
   data: {\"type\":\"content_block_stop\",\"index\":1}\n\n\
   event: message_delta\n\
   data: \
   {\"type\":\"message_delta\",\"delta\":{\"stop_reason\":\"tool_use\"},\"usage\":{\"output_tokens\":5}}\n\n\
   event: message_stop\n\
   data: {\"type\":\"message_stop\"}\n\n"
;;

let anthropic_sse_frame_message_start =
  "event: message_start\n\
   data: \
   {\"type\":\"message_start\",\"message\":{\"id\":\"msg-1\",\"type\":\"message\",\"role\":\"assistant\",\"model\":\"mock\",\"content\":[],\"stop_reason\":null,\"usage\":{\"input_tokens\":10,\"output_tokens\":0,\"cache_creation_input_tokens\":0,\"cache_read_input_tokens\":0}}}\n\n"
;;

let anthropic_sse_frame_content_block_start =
  "event: content_block_start\n\
   data: \
   {\"type\":\"content_block_start\",\"index\":0,\"content_block\":{\"type\":\"text\",\"text\":\"\"}}\n\n"
;;

let anthropic_sse_frame_delta text =
  Printf.sprintf
    "event: content_block_delta\n\
     data: \
     {\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"text_delta\",\"text\":\"%s\"}}\n\n"
    text
;;

let anthropic_sse_frame_block_stop =
  "event: content_block_stop\ndata: {\"type\":\"content_block_stop\",\"index\":0}\n\n"
;;

let anthropic_sse_frame_usage_only =
  "event: message_delta\n\
   data: \
   {\"type\":\"message_delta\",\"delta\":{\"stop_reason\":\"end_turn\"},\"usage\":{\"output_tokens\":5}}\n\n"
;;

let anthropic_sse_frame_message_stop = "event: message_stop\ndata: {\"type\":\"message_stop\"}\n\n"

(* The tail every Anthropic turn ends with, in the order the wire sends it. *)
let anthropic_sse_frame_stop =
  anthropic_sse_frame_block_stop ^ anthropic_sse_frame_usage_only ^ anthropic_sse_frame_message_stop
;;

let anthropic_sse_frame_thinking_block_start =
  "event: content_block_start\n\
   data: \
   {\"type\":\"content_block_start\",\"index\":0,\"content_block\":{\"type\":\"thinking\",\"thinking\":\"\"}}\n\n"
;;

let anthropic_sse_frame_thinking_delta text =
  Printf.sprintf
    "event: content_block_delta\n\
     data: \
     {\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"thinking_delta\",\"thinking\":\"%s\"}}\n\n"
    text
;;

(* Thinking-only prelude (block 0) followed by a deliverable text answer
   (block 1). Used by the mock-clock cutoff tests: the cutoff must fire
   while still inside the block-0 thinking deltas, and the trailing text
   answer lets the no-advance control finalize [Ok]. *)
let anthropic_thinking_then_answer_frames ~frame_gap_s =
  [ 0.0, anthropic_sse_frame_message_start
  ; frame_gap_s, anthropic_sse_frame_thinking_block_start
  ; frame_gap_s, anthropic_sse_frame_thinking_delta "t1"
  ; frame_gap_s, anthropic_sse_frame_thinking_delta "t2"
  ; frame_gap_s, anthropic_sse_frame_thinking_delta "t3"
  ; ( frame_gap_s
    , "event: content_block_stop\ndata: {\"type\":\"content_block_stop\",\"index\":0}\n\n"
    )
  ; ( frame_gap_s
    , "event: content_block_start\n\
       data: \
       {\"type\":\"content_block_start\",\"index\":1,\"content_block\":{\"type\":\"text\",\"text\":\"\"}}\n\n"
    )
  ; ( frame_gap_s
    , "event: content_block_delta\n\
       data: \
       {\"type\":\"content_block_delta\",\"index\":1,\"delta\":{\"type\":\"text_delta\",\"text\":\"answer\"}}\n\n"
    )
  ; ( frame_gap_s
    , "event: content_block_stop\n\
       data: {\"type\":\"content_block_stop\",\"index\":1}\n\n\
       event: message_delta\n\
       data: \
       {\"type\":\"message_delta\",\"delta\":{\"stop_reason\":\"end_turn\"},\"usage\":{\"output_tokens\":5}}\n\n\
       event: message_stop\n\
       data: {\"type\":\"message_stop\"}\n\n" )
  ]
;;

let read_http_request flow =
  let reader = Eio.Buf_read.of_flow flow ~max_size:8192 in
  let _request_line = Eio.Buf_read.line reader in
  let rec read_headers content_length =
    match Eio.Buf_read.line reader with
    | "" -> content_length
    | line ->
      let lower = String.lowercase_ascii line in
      let content_length =
        if String.starts_with ~prefix:"content-length:" lower
        then (
          let value = String.sub line 15 (String.length line - 15) |> String.trim in
          match int_of_string_opt value with
          | Some n -> n
          | None -> content_length)
        else content_length
      in
      read_headers content_length
    | exception End_of_file -> content_length
  in
  let content_length = read_headers 0 in
  if content_length > 0 then ignore (Eio.Buf_read.take content_length reader : string)
;;

let start_raw_sse_server ~sw ~net ~clock delayed_frames =
  let port = fresh_port () in
  let socket =
    Eio.Net.listen
      net
      ~sw
      ~backlog:8
      ~reuse_addr:true
      (`Tcp (Eio.Net.Ipaddr.V4.loopback, port))
  in
  Eio.Fiber.fork ~sw (fun () ->
    Eio.Net.accept_fork
      ~sw
      socket
      ~on_error:(fun _ -> ())
      (fun flow _addr ->
         try
           read_http_request flow;
           Eio.Flow.copy_string
             "HTTP/1.1 200 OK\r\n\
              Content-Type: text/event-stream\r\n\
              Connection: close\r\n\
              \r\n"
             flow;
           List.iter
             (fun (delay_sec, frame) ->
                if delay_sec > 0.0 then Eio.Time.sleep clock delay_sec;
                Eio.Flow.copy_string frame flow)
             delayed_frames
         with
         | _ -> ()));
  Printf.sprintf "http://127.0.0.1:%d" port
;;

(* Advance beyond both removed provider-kind defaults (60s cloud, 600s
   Ollama) while the client is awaiting its first protocol line. [Connected]
   proves the HTTP body callback has started before the controller jumps the
   mock clock and releases the server body. *)
let removed_provider_idle_defaults_upper_bound_s = 601.0

let start_controlled_body_server ~sw ~net ?content_length ~content_type send =
  let socket =
    Eio.Net.listen
      net
      ~sw
      ~backlog:8
      ~reuse_addr:true
      (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0))
  in
  let port =
    match Eio.Net.listening_addr socket with
    | `Tcp (_, port) -> port
    | `Unix _ -> invalid_arg "expected a TCP listening socket"
  in
  Eio.Fiber.fork ~sw (fun () ->
    Eio.Net.accept_fork
      ~sw
      socket
      ~on_error:(fun _ -> ())
      (fun flow _addr ->
         try
           read_http_request flow;
           let framing =
             match content_length with
             | None -> ""
             | Some length -> Printf.sprintf "Content-Length: %d\r\n" length
           in
           Eio.Flow.copy_string
             (Printf.sprintf
                "HTTP/1.1 200 OK\r\nContent-Type: %s\r\n%sConnection: close\r\n\r\n"
                content_type
                framing)
             flow;
           send flow
         with
         | _ -> ()));
  Printf.sprintf "http://127.0.0.1:%d" port
;;

let start_clock_jump_stream_server ~sw ~net ~release_body ~content_type body =
  start_controlled_body_server ~sw ~net ~content_type (fun flow ->
    Eio.Promise.await release_body;
    Eio.Flow.copy_string body flow)
;;

let start_sse_server
      ~sw
      ~net
      ?capture_body
      ?capture_path
      ?on_request
      ?(content_type = "text/event-stream")
      response_body
  =
  let port = fresh_port () in
  let handler _conn req body =
    let request_body = Eio.Buf_read.(of_flow ~max_size:max_int body |> take_all) in
    (match capture_body with
     | Some seen -> seen := Some request_body
     | None -> ());
    (match capture_path with
     | Some seen -> seen := Some (Cohttp.Request.uri req |> Uri.path)
     | None -> ());
    Option.iter (fun on_request -> on_request ()) on_request;
    let headers = Cohttp.Header.of_list [ "content-type", content_type ] in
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

let test_complete_stream_refused_frame_diagnostics () =
  (* Regression test: with_refused_frame_sink must never re-execute fn () if fn ()
     itself raises Effect.Unhandled inside an Eio fiber. *)
  (let module Probe = struct type _ Effect.t += Unhandled_probe : unit Effect.t end in
   Eio_main.run @@ fun _env ->
   let calls = ref 0 in
   let raised =
     try
       Complete_stream_diagnostic.with_refused_frame_sink
         (Some (fun _ -> ()))
         (fun () ->
            incr calls;
            Effect.perform Probe.Unhandled_probe);
       false
     with
     | Effect.Unhandled Probe.Unhandled_probe -> true
   in
   check bool "Unhandled effect from fn propagates" true raised;
   check int "fn invoked exactly once despite Effect.Unhandled" 1 !calls);
  Eio_main.run @@ fun env ->
  List.iter (fun format ->
    let dir = Filename.temp_dir "stream-diagnostic" "" in
    let path = Filename.concat dir "frames" in
    let sink_for_destination = function
      | None -> None
      | Some destination ->
        Some (Complete_stream_diagnostic.append_refused_frame_to_path ~path:destination)
    in
    let read_dump () =
      if Sys.file_exists path then In_channel.with_open_bin path In_channel.input_all
      else "" in
    Fun.protect
      ~finally:(fun () ->
        if Sys.file_exists path then Sys.remove path;
        Unix.rmdir dir)
      (fun () ->
        let run ~destination ~writes ~raw ~redacted ~verbatim =
          let before = read_dump () in
          Complete_stream_diagnostic.with_refused_frame_sink
            (sink_for_destination destination)
            (fun () ->
          try
            Eio.Switch.run @@ fun sw ->
            let content_type, body, config = match format with
              | Http_client.Sse ->
                  "text/event-stream", "data: " ^ raw ^ "\n\n", (fun url -> make_config url)
              | Http_client.Ndjson ->
                  "application/x-ndjson", raw ^ "\n",
                  make_config ~kind:Provider_config.Ollama ~request_path:"/api/chat" in
            let url = start_sse_server ~sw ~net:env#net ~content_type body in
            let failures = ref [] in
            let summaries = ref [] in
            let on_event = function
              | Types.SSEParseFailed { reason; raw } ->
                  failures := (Http_client.Sse, reason, raw, read_dump ()) :: !failures
              | Types.NDJSONParseFailed { reason; raw } ->
                  failures := (Http_client.Ndjson, reason, raw, read_dump ()) :: !failures
              | _ -> () in
            let on_telemetry = function
              | Telemetry_event.Streaming_summary { terminal; _ } ->
                  summaries := (terminal, read_dump ()) :: !summaries
              | _ -> () in
            let message = match
              (Complete.complete_stream ~sw ~net:env#net ~config:(config url)
                ~messages ~on_event ~on_telemetry ()).Llm_provider.Completion_outcome.result
            with
              | Error (Http_client.ProviderFailure
                  { kind = Http_client.Provider_wire_error
                      { format = actual; kind = Http_client.Malformed_payload }; message }) ->
                  check bool "diagnostic preserves the returned wire format" true (actual = format);
                  message
              | Error _ -> fail "diagnostic changed the typed malformed-frame error"
              | Ok _ -> fail "malformed frame unexpectedly completed" in
            let reason = match !failures with
              | [(actual_format, reason, actual_raw, at_failure)] ->
                  check bool "failure event preserves wire format" true (actual_format = format);
                  check string "failure event retains the full raw frame" raw actual_raw;
                  check string "failure event precedes diagnostic append" before at_failure;
                  reason
              | _ -> fail "expected exactly one malformed-frame event" in
            let label = Http_client.provider_wire_format_to_string format in
            let excerpt =
              if String.length redacted <= 256 then redacted
              else String.sub redacted 0 256 ^ "...(truncated)" in
            check string "returned message keeps its redacted bounded excerpt"
              (Printf.sprintf "%s parse failed: %s raw=%S"
                (String.uppercase_ascii label) reason excerpt) message;
            let expected =
              if writes then
                before ^ Printf.sprintf "%s\t%s\t%d\tverbatim=%b\t%s\n"
                  (String.uppercase_ascii label) reason (String.length raw)
                  verbatim (String.escaped redacted)
              else before in
            check string "one full diagnostic append, or no write when disabled/unavailable"
              expected (read_dump ());
            (match !summaries with
             | [(terminal, at_summary)] ->
                 check bool "terminal summary preserves the wire failure" true
                   (terminal = Telemetry_event.Terminal_error (label ^ "_wire_error"));
                 check string "terminal summary follows diagnostic append" expected at_summary
             | _ -> fail "expected exactly one terminal summary");
            Eio.Switch.fail sw Exit
          with Exit -> ())
        in
        let raw = "{\"pad\":\"" ^ String.make 900 'x' in
        run ~destination:None ~writes:false ~raw ~redacted:raw ~verbatim:true;
        run ~destination:(Some "") ~writes:false ~raw ~redacted:raw ~verbatim:true;
        check bool "disabled sink creates no diagnostic file" false (Sys.file_exists path);
        run ~destination:(Some path) ~writes:true ~raw ~redacted:raw ~verbatim:true;
        check int "new diagnostic file grants no group or other permissions" 0
          ((Unix.stat path).st_perm land 0o077);
        let raw =
          "{\"authorization\":\"Bearer sk-live-abcdefghijklmnopqrstuvwxyz\",\"pad\":\""
          ^ String.make 900 'x' in
        let redacted =
          "{\"authorization\":\"Bearer [REDACTED]\",\"pad\":\"" ^ String.make 900 'x' in
        run ~destination:(Some path) ~writes:true ~raw ~redacted ~verbatim:false;
        (* A directory fails even when tests run with elevated filesystem privileges. *)
        run ~destination:(Some dir) ~writes:false ~raw ~redacted ~verbatim:false))
    [Http_client.Sse; Http_client.Ndjson]
;;

let test_complete_injected_http_transport_preserves_stream_status_metrics () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let url = start_sse_server ~sw ~net:env#net (anthropic_sse_response "streamed") in
    let transport = Complete.make_http_transport ~sw ~net:env#net () in
    let status_calls = ref [] in
    let metrics : Metrics.t =
      { Metrics.noop with
        on_http_status =
          (fun ~provider ~model_id ~status ->
            status_calls := (provider, model_id, status) :: !status_calls)
      }
    in
    (match
       (Complete.complete_stream
         ~sw
         ~net:env#net
         ~transport
         ~config:(make_config url)
         ~messages
         ~metrics
         ~on_event:(fun _ -> ())
         ()).Llm_provider.Completion_outcome.result
     with
     | Ok _ -> ()
     | Error _ -> fail "expected injected HTTP transport stream to succeed");
    check
      (list (triple string string int))
      "injected HTTP transport preserves response status"
      [ "anthropic", "test-model", 200 ]
      (List.rev !status_calls);
    Eio.Switch.fail sw Exit
  with
  | Exit -> ()
;;

let text_of_response (resp : Types.api_response) =
  List.filter_map
    (function
      | Llm_provider.Types.Text s -> Some s
      | _ -> None)
    resp.content
  |> String.concat ""
;;

let check_kimi_anthropic_request ~expected_path ~stream ~captured_body ~captured_path =
  (match captured_path with
   | Some path -> check string "Kimi request path" expected_path path
   | None -> fail "server did not capture Kimi request path");
  match captured_body with
  | Some body ->
    let json = Yojson.Safe.from_string body in
    let open Yojson.Safe.Util in
    check string "Kimi model" "kimi-for-coding" (json |> member "model" |> to_string);
    check
      string
      "Anthropic top-level system"
      "Kimi system"
      (json |> member "system" |> to_string);
    check bool "stream flag" stream (json |> member "stream" |> to_bool);
    (match json |> member "stream_options" with
     | `Null -> ()
     | _ -> fail "Anthropic Messages request must not carry OpenAI stream_options")
  | None -> fail "server did not capture Kimi request body"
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
         ~sw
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

let test_complete_kimi_anthropic_stream_codec () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let captured_body = ref None in
    let captured_path = ref None in
    let url =
      start_sse_server
        ~sw
        ~net:env#net
        ~capture_body:captured_body
        ~capture_path:captured_path
        (anthropic_sse_response "kimi stream")
    in
    (match
       (Complete.complete_stream
         ~sw
         ~net:env#net
         ~config:(make_kimi_config url)
         ~messages
         ~on_event:(fun _ -> ())
         ()).Llm_provider.Completion_outcome.result
     with
     | Ok resp -> check string "Kimi stream text" "kimi stream" (text_of_response resp)
     | Error _ -> fail "expected Kimi Anthropic Messages SSE response to parse");
    check_kimi_anthropic_request
      ~expected_path:"/v1/messages"
      ~stream:true
      ~captured_body:!captured_body
      ~captured_path:!captured_path;
    Eio.Switch.fail sw Exit
  with
  | Exit -> ()
;;

let test_complete_request_wire_observer_sees_exact_stream_body () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let captured_body = ref None in
    let observed = ref [] in
    let http_events = ref [] in
    let http_observer = Http_request_observer.create (fun event -> http_events := event :: !http_events; Ok ()) in
    let url =
      start_sse_server
        ~sw
        ~net:env#net
        ~capture_body:captured_body
        (anthropic_sse_response "observed stream")
    in
    let request_wire_observer observation =
      observed := observation :: !observed;
      Ok ()
    in
    (match
       Http_request_observer.with_observer http_observer (fun () -> (Complete.complete_stream
         ~sw
         ~net:env#net
         ~capture_id:"stream-request-1"
         ~request_wire_observer
         ~config:(make_kimi_config url)
         ~messages
         ~on_event:(fun _ -> ())
         ()).Llm_provider.Completion_outcome.result)
     with
     | Ok resp -> check string "stream response" "observed stream" (text_of_response resp)
     | Error _ -> fail "request observation changed the streaming provider result");
    (match !captured_body, !observed with
     | Some body, [ observation ] ->
       check_observed_request_metadata ~body http_events;
       check
         (option string)
         "capture id"
         (Some "stream-request-1")
         observation.Request_wire_observer.capture_id;
       check string "provider" "kimi" observation.provider;
       check string "model" "kimi-for-coding" observation.model;
       check string "codec" "anthropic-messages" observation.http_codec;
       check bool "stream" true observation.stream;
       check int "exact bytes" (String.length body) observation.body_bytes;
       check
         string
         "exact digest"
         Agent_core_sha256.(to_hex (digest_string body))
         observation.body_sha256
     | None, _ -> fail "SSE server did not capture the request body"
     | Some _, _ -> fail "stream request observer was not invoked exactly once");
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
    (match (Complete.complete ~sw ~net:env#net ~config ~messages ()).Llm_provider.Completion_outcome.result with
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

let test_complete_stream_ok () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let url =
      start_sse_server ~sw ~net:env#net (anthropic_sse_response "streamed text")
    in
    let config = make_config url in
    let events = ref [] in
    let on_event evt = events := evt :: !events in
    match (Complete.complete_stream ~sw ~net:env#net ~config ~messages ~on_event ()).Llm_provider.Completion_outcome.result with
    | Ok resp ->
      let text =
        List.filter_map
          (function
            | Llm_provider.Types.Text s -> Some s
            | _ -> None)
          resp.content
        |> String.concat ""
      in
      check string "text" "streamed text" text;
      check bool "events received" true (List.length !events > 0);
      Eio.Switch.fail sw Exit
    | Error _ -> fail "expected Ok"
  with
  | Exit -> ()
;;

let test_complete_stream_preserves_thinking_signature () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let url =
      start_sse_server ~sw ~net:env#net anthropic_sse_thinking_signature_tool_response
    in
    let config = make_config url in
    match
      (Complete.complete_stream
        ~sw
        ~net:env#net
        ~config
        ~messages
        ~on_event:(fun _ -> ())
        ()).Llm_provider.Completion_outcome.result
    with
    | Ok resp ->
      check bool "stop tool use" true (resp.stop_reason = Types.StopToolUse);
      (match resp.content with
       | [ Types.Thinking { signature; content }; Types.ToolUse { id; name; input } ] ->
         check bool "thinking signature" true (signature = Some "sig_opaque");
         check string "thinking content" "Need a lookup." content;
         check string "tool id" "tu_1" id;
         check string "tool name" "lookup" name;
         check
           string
           "tool arg"
           "weather"
           (Yojson.Safe.Util.member "q" input |> Yojson.Safe.Util.to_string)
       | _ -> fail "expected thinking + tool use");
      Eio.Switch.fail sw Exit
    | Error _ -> fail "expected Ok"
  with
  | Exit -> ()
;;

let test_complete_stream_malformed_payload_is_wire_error () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let url = start_sse_server ~sw ~net:env#net "data: {not-json\n\n" in
    let status_calls = ref [] in
    let metrics : Metrics.t =
      { Metrics.noop with
        on_http_status =
          (fun ~provider ~model_id ~status ->
            status_calls := (provider, model_id, status) :: !status_calls)
      }
    in
    (match
       (Complete.complete_stream
         ~sw
         ~net:env#net
         ~config:(make_config url)
         ~messages
         ~metrics
         ~on_event:(fun _ -> ())
         ()).Llm_provider.Completion_outcome.result
     with
     | Error
         (Http_client.ProviderFailure
            { kind =
                Http_client.Provider_wire_error
                  { format = Http_client.Sse; kind = Http_client.Malformed_payload }
            ; _
            }) -> ()
     | Error _ -> fail "expected typed malformed SSE payload"
     | Ok _ -> fail "malformed SSE payload must not complete successfully");
    (match !status_calls with
     | [ ("anthropic", "test-model", 200) ] -> ()
     | [ (_, _, status) ] -> fail (Printf.sprintf "expected 200, got %d" status)
     | _ -> fail "expected exactly one status call for malformed SSE");
    Eio.Switch.fail sw Exit
  with
  | Exit -> ()
;;

(* A structurally valid provider error envelope is NOT a wire failure. The
   summary used to say [sse_wire_error] while the returned error said
   [Provider_reported_error] — the two halves of the same stream disagreed. *)
let test_complete_provider_error_envelope_is_not_a_wire_error () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let url =
      start_sse_server
        ~sw
        ~net:env#net
        "data: {\"error\":{\"type\":\"rate_limit_exceeded\",\"message\":\"slow down\"}}\n\n"
    in
    let telemetry = ref [] in
    (match
       (Complete.complete_stream
         ~sw
         ~net:env#net
         ~config:(make_openai_config url)
         ~messages
         ~on_event:(fun _ -> ())
         ~on_telemetry:(fun event -> telemetry := event :: !telemetry)
         ()).Llm_provider.Completion_outcome.result
     with
     | Error
         (Http_client.ProviderFailure
            { kind = Http_client.Provider_reported_error { error_type = Some _ }; _ }) ->
       ()
     | Error _ -> fail "expected a typed provider-reported error"
     | Ok _ -> fail "a provider error envelope must not complete successfully");
    let terminal =
      List.find_map
        (function
          | Telemetry_event.Streaming_summary { terminal; _ } -> Some terminal
          | _ -> None)
        !telemetry
    in
    check
      (option (testable Telemetry_event.pp_streaming_terminal ( = )))
      "provider-reported envelope is not summarised as a wire failure"
      (Some (Telemetry_event.Terminal_error "provider_stream_error"))
      terminal;
    Eio.Switch.fail sw Exit
  with
  | Exit -> ()
;;

(* A provider condition declared inside the stream -- a mid-stream error whose
   numeric code is 502 -- is returned as that [HttpError], with only the error
   object as its body. The summary is labelled from the error returned, the
   label any [HttpError] the stream returns gets, not [provider_stream_error],
   which names a returned [Provider_reported_error]. *)
let test_complete_declared_provider_condition_is_that_http_error () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let url =
      start_sse_server
        ~sw
        ~net:env#net
        "data: {\"id\":\"c\",\"model\":\"m\",\"error\":{\"code\":502,\"message\":\"Provider disconnected\"},\"choices\":[{\"index\":0,\"delta\":{\"content\":\"partial\"},\"finish_reason\":\"error\"}]}\n\n"
    in
    let telemetry = ref [] in
    (match
       (Complete.complete_stream
         ~sw
         ~net:env#net
         ~config:(make_openai_config url)
         ~messages
         ~on_event:(fun _ -> ())
         ~on_telemetry:(fun event -> telemetry := event :: !telemetry)
         ()).Llm_provider.Completion_outcome.result
     with
     | Error
         (Http_client.HttpError
            { code = 502; body = Http_client.Received body; retry_after_header = None }) ->
       check
         string
         "the refusal body is the error object alone"
         {|{"error":{"code":502,"message":"Provider disconnected"}}|}
         body
     | Error _ -> fail "expected the declared 502 as an HttpError"
     | Ok _ -> fail "a mid-stream provider error must not complete successfully");
    let terminal =
      List.find_map
        (function
          | Telemetry_event.Streaming_summary { terminal; _ } -> Some terminal
          | _ -> None)
        !telemetry
    in
    check
      (option (testable Telemetry_event.pp_streaming_terminal ( = )))
      "the summary names the returned HttpError"
      (Some (Telemetry_event.Terminal_error "sse_stream_error: HTTP 502"))
      terminal;
    Eio.Switch.fail sw Exit
  with
  | Exit -> ()
;;

let test_complete_ollama_malformed_ndjson_is_wire_error () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let url =
      start_sse_server ~sw ~net:env#net ~content_type:"application/x-ndjson" "{not-json\n"
    in
    let telemetry = ref [] in
    (match
       (Complete.complete_stream
         ~sw
         ~net:env#net
         ~config:(make_config ~kind:Provider_config.Ollama ~request_path:"/api/chat" url)
         ~messages
         ~on_event:(fun _ -> ())
         ~on_telemetry:(fun event -> telemetry := event :: !telemetry)
         ()).Llm_provider.Completion_outcome.result
     with
     | Error
         (Http_client.ProviderFailure
            { kind =
                Http_client.Provider_wire_error
                  { format = Http_client.Ndjson; kind = Http_client.Malformed_payload }
            ; _
            }) -> ()
     | Error _ -> fail "expected typed malformed NDJSON payload"
     | Ok _ -> fail "malformed NDJSON payload must not complete successfully");
    let terminal =
      List.find_map
        (function
          | Telemetry_event.Streaming_summary { terminal; _ } -> Some terminal
          | _ -> None)
        !telemetry
    in
    check
      (option (testable Telemetry_event.pp_streaming_terminal ( = )))
      "NDJSON telemetry keeps its wire format"
      (Some (Telemetry_event.Terminal_error "ndjson_wire_error"))
      terminal;
    Eio.Switch.fail sw Exit
  with
  | Exit -> ()
;;

let test_complete_ollama_provider_error_is_not_wire_error () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let url =
      start_sse_server
        ~sw
        ~net:env#net
        ~content_type:"application/x-ndjson"
        {|{"error":"model failed"}
|}
    in
    let telemetry = ref [] in
    let events = ref [] in
    (match
       (Complete.complete_stream
         ~sw
         ~net:env#net
         ~config:(make_config ~kind:Provider_config.Ollama ~request_path:"/api/chat" url)
         ~messages
         ~on_event:(fun event -> events := event :: !events)
         ~on_telemetry:(fun event -> telemetry := event :: !telemetry)
         ()).Llm_provider.Completion_outcome.result
     with
     | Error
         (Http_client.ProviderFailure
            { kind = Http_client.Provider_reported_error { error_type = None }; _ }) -> ()
     | Error _ -> fail "expected a typed provider-reported error"
     | Ok _ -> fail "a provider error envelope must not complete successfully");
    let ndjson_errors =
      List.filter_map
        (function
          | Types.NDJSONError { message; error_type = None; raw } -> Some (message, raw)
          | Types.NDJSONError { error_type = Some _; _ } -> None
          | _ -> None)
        !events
    in
    check
      bool
      "Ollama provider error is not relabelled as SSE"
      true
      (not
         (List.exists
            (function
              | Types.SSEError _ -> true
              | _ -> false)
            !events));
    (match ndjson_errors with
     | [ (message, raw) ] ->
       check string "NDJSON provider error message" "model failed" message;
       check string "NDJSON provider error raw" {|{"error":"model failed"}|} raw
     | _ -> fail "Ollama provider error must remain exactly one NDJSON event");
    let terminal =
      List.find_map
        (function
          | Telemetry_event.Streaming_summary { terminal; _ } -> Some terminal
          | _ -> None)
        !telemetry
    in
    check
      (option (testable Telemetry_event.pp_streaming_terminal ( = )))
      "provider error telemetry is not a wire failure"
      (Some (Telemetry_event.Terminal_error "provider_stream_error"))
      terminal;
    Eio.Switch.fail sw Exit
  with
  | Exit -> ()
;;

let test_complete_ollama_missing_required_ndjson_field_is_wire_error () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let url =
      start_sse_server
        ~sw
        ~net:env#net
        ~content_type:"application/x-ndjson"
        {|{"model":"test-model","message":{"role":"assistant","content":"before"},"done":false}
{}
{"model":"test-model","message":{"role":"assistant","content":"after"},"done":true,"done_reason":"stop"}
|}
    in
    (match
       (Complete.complete_stream
         ~sw
         ~net:env#net
         ~config:(make_config ~kind:Provider_config.Ollama ~request_path:"/api/chat" url)
         ~messages
         ~on_event:(fun _ -> ())
         ~on_telemetry:(fun _ -> ())
         ()).Llm_provider.Completion_outcome.result
     with
     | Error
         (Http_client.ProviderFailure
            { kind =
                Http_client.Provider_wire_error
                  { format = Http_client.Ndjson; kind = Http_client.Malformed_payload }
            ; _
            }) -> ()
     | Error _ -> fail "expected typed malformed NDJSON payload"
     | Ok _ -> fail "missing required NDJSON field must not complete successfully");
    Eio.Switch.fail sw Exit
  with
  | Exit -> ()
;;

let test_complete_ollama_incomplete_ndjson_preserves_wire_format () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let url =
      start_sse_server
        ~sw
        ~net:env#net
        ~content_type:"application/x-ndjson"
        {|{"model":"test-model","message":{"role":"assistant","content":"partial"},"done":false}
|}
    in
    let telemetry = ref [] in
    (match
       (Complete.complete_stream
         ~sw
         ~net:env#net
         ~config:(make_config ~kind:Provider_config.Ollama ~request_path:"/api/chat" url)
         ~messages
         ~on_event:(fun _ -> ())
         ~on_telemetry:(fun event -> telemetry := event :: !telemetry)
         ()).Llm_provider.Completion_outcome.result
     with
     | Error
         (Http_client.ProviderFailure
            { kind =
                Http_client.Provider_wire_error
                  { format = Http_client.Ndjson; kind = Http_client.Incomplete_stream }
            ; _
            }) -> ()
     | Error _ -> fail "expected typed incomplete NDJSON stream"
     | Ok _ -> fail "unterminated NDJSON stream must not complete successfully");
    let terminal =
      List.find_map
        (function
          | Telemetry_event.Streaming_summary { terminal; _ } -> Some terminal
          | _ -> None)
        !telemetry
    in
    check
      (option (testable Telemetry_event.pp_streaming_terminal ( = )))
      "incomplete NDJSON telemetry is not successful"
      (Some (Telemetry_event.Terminal_error "ndjson_wire_error"))
      terminal;
    Eio.Switch.fail sw Exit
  with
  | Exit -> ()
;;

let test_complete_stream_on_event_exception_is_nonfatal () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let url =
      start_sse_server ~sw ~net:env#net (anthropic_sse_response "streamed text")
    in
    let config = make_config url in
    let calls = ref 0 in
    let on_event _evt =
      incr calls;
      failwith "stream observer failed"
    in
    match (Complete.complete_stream ~sw ~net:env#net ~config ~messages ~on_event ()).Llm_provider.Completion_outcome.result with
    | Ok resp ->
      check string "text" "streamed text" (text_of_response resp);
      check bool "callback invoked" true (!calls > 0);
      Eio.Switch.fail sw Exit
    | Error _ -> fail "expected Ok"
  with
  | Exit -> ()
;;

let test_complete_stream_wire_observer_rejection_is_typed_nonfatal () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let token = "Authorization: Bearer opaque-token" in
    let url = start_sse_server ~sw ~net:env#net (anthropic_sse_response token) in
    let config = make_config url in
    let observations = ref [] in
    let telemetry = ref [] in
    let wire_observer observation =
      observations := observation :: !observations;
      Error Wire_observer.{ reason = "caller queue unavailable" }
    in
    match
      (Complete.complete_stream
        ~sw
        ~net:env#net
        ~capture_id:"request-wire-1"
        ~wire_observer
        ~config
        ~messages
        ~on_event:(fun _ -> ())
        ~on_telemetry:(fun event -> telemetry := event :: !telemetry)
        ()).Llm_provider.Completion_outcome.result
    with
    | Error _ -> fail "wire observer rejection changed the provider result"
    | Ok response ->
      check string "provider response preserved" token (text_of_response response);
      check bool "raw chunks were offered" true (List.length !observations > 0);
      List.iter
        (fun (observation : Wire_observer.observation) ->
           check
             (option string)
             "exact capture id"
             (Some "request-wire-1")
             observation.capture_id;
           check string "exact provider" "anthropic" observation.provider;
           check string "exact model" "test-model" observation.model;
           check
             bool
             "raw token absent"
             false
             (Agent_core_strings.contains_substring ~needle:token ~haystack:observation.redacted_chunk))
        !observations;
      check
        bool
        "redacted token observed"
        true
        (List.exists
           (fun (observation : Wire_observer.observation) ->
              Agent_core_strings.contains_substring ~needle:"[REDACTED]" ~haystack:observation.redacted_chunk)
           !observations);
      let failures =
        List.filter_map
          (function
            | Telemetry_event.Wire_observer_failure failure -> Some failure
            | _ -> None)
          !telemetry
      in
      check
        int
        "one failure per rejected offer"
        (List.length !observations)
        (List.length failures);
      List.iter
        (fun (failure : Wire_observer.failure) ->
           match failure.cause with
           | Observer_rejected { reason } ->
             check string "exact rejection" "caller queue unavailable" reason
           | Observer_raised _ -> fail "rejection was relabelled as an exception")
        failures;
      Eio.Switch.fail sw Exit
  with
  | Exit -> ()
;;

let test_complete_stream_wire_failure_telemetry_exception_is_nonfatal () =
  let diagnostics = ref [] in
  Diag.with_sink
    (fun _level ~ctx message -> diagnostics := (ctx, message) :: !diagnostics)
    (fun () ->
       Eio_main.run
       @@ fun env ->
       try
         Eio.Switch.run
         @@ fun sw ->
         let url =
           start_sse_server ~sw ~net:env#net (anthropic_sse_response "streamed text")
         in
         let config = make_config url in
         let observer_calls = ref 0 in
         let wire_observer _observation =
           incr observer_calls;
           failwith "wire observer unavailable"
         in
         let on_telemetry = function
           | Telemetry_event.Wire_observer_failure _ ->
             failwith "telemetry observer unavailable"
           | _ -> ()
         in
         (match
            (Complete.complete_stream
              ~sw
              ~net:env#net
              ~wire_observer
              ~config
              ~messages
              ~on_event:(fun _ -> ())
              ~on_telemetry
              ()).Llm_provider.Completion_outcome.result
          with
          | Error _ ->
            fail "wire failure telemetry callback exception changed the provider result"
          | Ok response ->
            check
              string
              "provider response preserved"
              "streamed text"
              (text_of_response response));
         check bool "wire observer invoked" true (!observer_calls > 0);
         check
           bool
           "telemetry callback failure reached diagnostic fallback"
           true
           (List.exists
              (fun (ctx, message) ->
                 String.equal ctx "wire_observer"
                 && Agent_core_strings.contains_substring ~needle:"telemetry observer unavailable" ~haystack:message
                 && Agent_core_strings.contains_substring ~needle:"wire observer unavailable" ~haystack:message)
              !diagnostics);
         Eio.Switch.fail sw Exit
       with
       | Exit -> ())
;;

let test_complete_stream_transport_on_event_exception_is_nonfatal () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let calls = ref 0 in
  let transport =
    { (make_transport (Ok (mock_transport_response "transport streamed"))) with
      invoke_stream =
        (fun ?on_telemetry:_ ~on_event _req ->
          on_event
            (Types.ContentBlockDelta { index = 0; delta = Types.TextDelta "ignored" });
          Completion_outcome.external_unobserved
            (Ok (mock_transport_response "transport streamed")))
    }
  in
  let on_event _evt =
    incr calls;
    failwith "transport observer failed"
  in
  let config = make_config "http://unused.test" in
  match
    (Complete.complete_stream ~sw ~net:env#net ~transport ~config ~messages ~on_event ()).Llm_provider.Completion_outcome.result
  with
  | Ok resp ->
    check string "text" "transport streamed" (text_of_response resp);
    check int "callback invoked" 1 !calls
  | Error _ -> fail "expected Ok"
;;

let test_complete_stream_preserves_repeated_incremental_text () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let url =
      start_raw_sse_server
        ~sw
        ~net:env#net
        ~clock:env#clock
        [ 0.0, anthropic_sse_frame_message_start
        ; 0.0, anthropic_sse_frame_content_block_start
        ; 0.0, anthropic_sse_frame_delta "ha"
        ; 0.0, anthropic_sse_frame_delta "ha"
        ; 0.0, anthropic_sse_frame_stop
        ]
    in
    let events = ref [] in
    let on_event event = events := event :: !events in
    match
      (Complete.complete_stream
        ~sw
        ~net:env#net
        ~config:(make_config url)
        ~messages
        ~on_event
        ()).Llm_provider.Completion_outcome.result
    with
    | Ok response ->
      check string "canonical response" "haha" (text_of_response response);
      let text_deltas =
        !events
        |> List.rev
        |> List.filter_map (function
          | Types.ContentBlockDelta { delta = Types.TextDelta text; _ } -> Some text
          | _ -> None)
      in
      check (list string) "canonical callbacks" [ "ha"; "ha" ] text_deltas;
      Eio.Switch.fail sw Exit
    | Error _ -> fail "canonical text stream did not complete"
  with
  | Exit -> ()
;;

let complete_stream_preserves_repeated_content ~reasoning () =
  Eio_main.run @@ fun env ->
  try Eio.Switch.run @@ fun sw ->
    let unit = "Each independent case uses the same starting premise.\n" in
    let repeated = String.concat "" (List.init 96 (fun _ -> unit)) in
    let later = "The cases now yield the answer." in
    let frame event fields =
      Printf.sprintf "event: %s\ndata: %s\n\n" event
        (Yojson.Safe.to_string (`Assoc (("type", `String event) :: fields))) in
    let initial_kind, delta_kind, content_key =
      if reasoning then "thinking", "thinking_delta", "thinking"
      else "text", "text_delta", "text" in
    let start index kind = frame "content_block_start"
      ["index",`Int index;"content_block",`Assoc ["type",`String kind;kind,`String ""]] in
    let delta index kind key text = frame "content_block_delta"
      ["index",`Int index;"delta",`Assoc ["type",`String kind;key,`String text]] in
    let stop index = frame "content_block_stop" ["index",`Int index] in
    let frames =
      [0.0,anthropic_sse_frame_message_start; 0.0,start 0 initial_kind]
      @ List.init 96 (fun _ -> 0.0,delta 0 delta_kind content_key unit)
      @ [0.0,stop 0; 0.0,start 1 "text"; 0.0,delta 1 "text_delta" "text" later;
         0.0,stop 1;0.0,anthropic_sse_frame_usage_only;0.0,anthropic_sse_frame_message_stop] in
    let url = start_raw_sse_server ~sw ~net:env#net ~clock:env#clock frames in
    let delivered = ref [] in
    let on_event = function
      | Types.ContentBlockDelta {delta=Types.TextDelta text | Types.ThinkingDelta text;_} ->
        delivered := text :: !delivered
      | _ -> () in
    (match (Complete.complete_stream ~sw ~net:env#net ~config:(make_config url)
              ~messages ~on_event ()).Llm_provider.Completion_outcome.result with
     | Error _ -> fail "valid repeating content must reach the provider terminal"
     | Ok response ->
       check bool "explicit provider terminal survives" true (response.stop_reason=Types.EndTurn);
       let canonical = List.filter_map (function
         | Types.Text text | Types.Thinking {content=text;_} -> Some text
         | _ -> None) response.content |> String.concat "" in
       check string "canonical repeated content and later answer" (repeated ^ later) canonical;
       check string "callbacks deliver every repeated fragment and later answer"
         (repeated ^ later) (String.concat "" (List.rev !delivered)));
    Eio.Switch.fail sw Exit
  with Exit -> ()
;;

let test_complete_stream_preserves_repeated_text () =
  complete_stream_preserves_repeated_content ~reasoning:false ()
;;

let test_complete_stream_preserves_repeated_reasoning () =
  complete_stream_preserves_repeated_content ~reasoning:true ()
;;

let test_complete_stream_replaces_invalid_content_with_typed_failure () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let image_start =
      "event: content_block_start\n\
       data: \
       {\"type\":\"content_block_start\",\"index\":0,\"content_block\":{\"type\":\"image\"}}\n\n"
    in
    let url =
      start_raw_sse_server
        ~sw
        ~net:env#net
        ~clock:env#clock
        [ 0.0, anthropic_sse_frame_message_start
        ; 0.0, image_start
        ; 0.0, anthropic_sse_frame_delta "must-not-render"
        ; 0.0, anthropic_sse_frame_stop
        ]
    in
    let events = ref [] in
    let on_event event = events := event :: !events in
    (match
       (Complete.complete_stream
         ~sw
         ~net:env#net
         ~config:(make_config url)
         ~messages
         ~on_event
         ()).Llm_provider.Completion_outcome.result
     with
     | Error _ -> ()
     | Ok _ -> fail "cross-kind content stream completed successfully");
    let events = List.rev !events in
    check bool "invalid raw text was suppressed" false
      (List.exists
         (function
           | Types.ContentBlockDelta { delta = Types.TextDelta "must-not-render"; _ } ->
             true
           | _ -> false)
         events);
    check int "one typed replacement failure" 1
      (List.fold_left
         (fun count -> function
            | Types.SSEParseFailed
                { reason =
                    "content_block_delta_kind_mismatch:index:0:block:image:delta:text"
                ; _
                } -> count + 1
            | _ -> count)
         0
         events);
    Eio.Switch.fail sw Exit
  with
  | Exit -> ()
;;

let test_complete_stream_active_chunks_can_exceed_idle_timeout_total () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Time.with_timeout_exn env#clock 5.0
    @@ fun () ->
    Eio.Switch.run
    @@ fun sw ->
    let clock = Eio_mock.Clock.make () in
    let received = Eio.Stream.create 1 in
    let idle_s = 0.08 in
    let send flow =
      let write frame = Eio.Flow.copy_string frame flow in
      write anthropic_sse_frame_message_start;
      write anthropic_sse_frame_content_block_start;
      List.iter
        (fun text ->
          write (anthropic_sse_frame_delta text);
          (* The next frame cannot already be buffered as the clock advances. *)
          Eio.Stream.take received;
          Eio.Fiber.yield ();
          Eio_mock.Clock.set_time clock (Eio.Time.now clock +. 0.03);
          Eio.Fiber.yield ())
        [ "active "; "long "; "stream" ];
      write anthropic_sse_frame_stop
    in
    let url =
      start_controlled_body_server ~sw ~net:env#net ~content_type:"text/event-stream" send
    in
    let config = make_config url in
    let deltas = ref [] in
    let on_event = function
      | Types.ContentBlockDelta { delta = Types.TextDelta text; _ } ->
        deltas := text :: !deltas;
        Eio.Stream.add received ()
      | _ -> ()
    in
    match
      (Complete.complete_stream
        ~sw
        ~net:env#net
        ~clock
        ~stream_idle_timeout_s:idle_s
        ~config
        ~messages
        ~on_event
        ()).Llm_provider.Completion_outcome.result
    with
    | Ok resp ->
      check string "text" "active long stream" (text_of_response resp);
      check (list string) "delivered deltas" [ "active "; "long "; "stream" ] (List.rev !deltas);
      check bool "total exceeds one idle interval" true (Eio.Time.now clock > idle_s);
      Eio.Switch.fail sw Exit
    | Error err ->
      fail
        (Printf.sprintf
           "expected active stream to complete, got %s"
           (match err with
            | Http_client.NetworkError { message; _ }
            | Http_client.Connect_failed { message; _ }
            | Http_client.TimeoutError { message; _ } -> message
            | Http_client.HttpError { code; _ } -> Printf.sprintf "HTTP %d" code
            | Http_client.AcceptRejected { reason } -> reason
            | Http_client.ProviderTerminal { message; _ } -> message
            | Http_client.ProviderFailure { message; _ } -> message))
  with
  | Exit -> ()
;;

let timeout_telemetry telemetry =
  List.filter_map
    (function
      | Telemetry_event.Timeout { timeout_type; _ } -> Some timeout_type
      | _ -> None)
    !telemetry
;;

(* Advance provider time only after the client has consumed the frame under
   test. Machine load cannot turn the intended body stall into a connection
   timeout. The real clock is only a watchdog for a deadlocked fixture. *)
let check_stream_stall ~frames ~received ~budget ~expected_phase ~expected_timeout
    ~check_message =
  Eio_main.run @@ fun env ->
  try
    Eio.Time.with_timeout_exn env#clock 5.0 @@ fun () ->
    Eio.Switch.run @@ fun sw ->
    let clock = Eio_mock.Clock.make () in
    let seen, acknowledge = Eio.Promise.create () in
    let first_event_timeout_s, stream_idle_timeout_s, seconds = match budget with
      | `First seconds -> Some seconds, None, seconds
      | `Idle seconds -> None, Some seconds, seconds
    in
    let send flow =
      List.iter (fun frame -> Eio.Flow.copy_string frame flow) frames;
      Eio.Promise.await seen;
      Eio.Fiber.yield ();
      Eio_mock.Clock.set_time clock (Eio.Time.now clock +. 2. *. seconds);
      Eio.Fiber.await_cancel ()
    in
    let url =
      start_controlled_body_server ~sw ~net:env#net ~content_type:"text/event-stream" send
    in
    let telemetry = ref [] in
    let result =
      Complete.complete_stream ~sw ~net:env#net ~clock ?first_event_timeout_s
        ?stream_idle_timeout_s ~config:(make_config url) ~messages
        ~on_event:(fun event -> if received event then Eio.Promise.resolve acknowledge ())
        ~on_telemetry:(fun event -> telemetry := event :: !telemetry) ()
    in
    match result.Llm_provider.Completion_outcome.result with
    | Error (Http_client.TimeoutError { phase; message }) ->
      check bool "the intended frame was read" true (Eio.Promise.is_resolved seen);
      check string "timeout phase" (Http_client.timeout_phase_to_label expected_phase)
        (Http_client.timeout_phase_to_label phase);
      check_message message;
      check (list (testable Telemetry_event.pp_timeout_type ( = )))
        "matching timeout telemetry" [ expected_timeout ] (timeout_telemetry telemetry);
      Eio.Switch.fail sw Exit
    | Ok _ -> fail "a stalled stream completed"
    | Error _ -> fail "expected a typed timeout"
  with
  | Exit -> ()
;;

let test_complete_stream_idle_after_output_keeps_the_production_state () =
  (* A block stop and a usage-only delta preserve the last production. *)
  check_stream_stall
    ~frames:[ anthropic_sse_frame_message_start; anthropic_sse_frame_content_block_start
            ; anthropic_sse_frame_delta "hello"; anthropic_sse_frame_block_stop
            ; anthropic_sse_frame_usage_only ]
    ~received:(function Types.MessageDelta { stop_reason = Some _; _ } -> true | _ -> false)
    ~budget:(`Idle 0.08)
    ~expected_phase:(Http_client.Stream_idle Http_client.Streaming_answer)
    ~expected_timeout:(Telemetry_event.Stream_idle Http_client.Streaming_answer)
    ~check_message:(check string "idle budget and state"
      "stream_idle_timeout_s deadline exceeded while streaming_answer")
;;

let test_complete_stream_first_event_timeout_telemetry_is_ttft () =
  check_stream_stall ~frames:[ anthropic_sse_frame_message_start ]
    ~received:(function Types.MessageStart _ -> true | _ -> false)
    ~budget:(`First 0.08) ~expected_phase:Http_client.First_token
    ~expected_timeout:Telemetry_event.Ttft_exceeded ~check_message:ignore
;;

let test_complete_stream_idle_timeout_still_fires () =
  check_stream_stall ~frames:[]
    ~received:(function Types.Connected -> true | _ -> false)
    ~budget:(`Idle 0.03) ~expected_phase:Http_client.First_token
    ~expected_timeout:Telemetry_event.Ttft_exceeded
    ~check_message:(fun message ->
      check bool "idle budget" true
        (String.starts_with ~prefix:"stream_idle_timeout_s deadline exceeded" message))
;;

let responses_sse_frame_created =
  "event: response.created\n\
   data: \
   {\"type\":\"response.created\",\"response\":{\"id\":\"resp-prelude-1\",\"model\":\"gpt-5.5\",\"status\":\"in_progress\",\"usage\":null}}\n\n"
;;

let responses_sse_frame_text_delta text =
  Printf.sprintf
    "event: response.output_text.delta\n\
     data: \
     {\"type\":\"response.output_text.delta\",\"output_index\":0,\"item_id\":\"msg_1\",\"delta\":%S}\n\n"
    text
;;

let responses_sse_frame_completed text =
  Printf.sprintf
    "event: response.completed\n\
     data: \
     {\"type\":\"response.completed\",\"response\":{\"id\":\"resp-prelude-1\",\"model\":\"gpt-5.5\",\"status\":\"completed\",\"output\":[{\"id\":\"msg_1\",\"type\":\"message\",\"role\":\"assistant\",\"content\":[{\"type\":\"output_text\",\"text\":%S}]}],\"usage\":{\"input_tokens\":3,\"output_tokens\":1,\"input_tokens_details\":{\"cached_tokens\":0}}}}\n\n"
    text
;;

(* The Responses surface opens with [response.created] before prefill. On
   2026-09-10 a gpt-5.6-luna turn was cut 164 s in with "stream_idle_timeout_s
   deadline exceeded while awaiting_first_delta": the opening frame had ended
   the first-event wait, so the silent prefill sat under the 120 s inter-token
   idle. Here the opening frame arrives at once and the first token 0.4 s
   later (> idle 0.1, < first-event 1.0), in the same write as the completion
   so that no idle window spans a server write boundary, and the turn must
   complete. *)
let test_complete_stream_responses_prelude_keeps_first_event_budget () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let url =
      start_raw_sse_server
        ~sw
        ~net:env#net
        ~clock:env#clock
        [ 0.0, responses_sse_frame_created
        ; 0.4, responses_sse_frame_text_delta "late" ^ responses_sse_frame_completed "late"
        ]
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
    match
      (Complete.complete_stream
        ~sw
        ~net:env#net
        ~clock:env#clock
        ~stream_idle_timeout_s:0.1
        ~first_event_timeout_s:1.0
        ~config
        ~messages
        ~on_event:(fun _ -> ())
        ()).Llm_provider.Completion_outcome.result
    with
    | Ok resp ->
      check string "text" "late" (text_of_response resp);
      Eio.Switch.fail sw Exit
    | Error (Http_client.TimeoutError { message; phase; _ }) ->
      fail
        (Printf.sprintf
           "the opening frame ended the first-event wait (phase %s): %s"
           (Http_client.timeout_phase_to_label phase)
           message)
    | Error _ -> fail "expected the Responses stream to complete"
  with
  | Exit -> ()
;;

(* Bug #10 regression (38-bug campaign): actively streaming reasoning
   deltas are stream LIVENESS, not idleness. Each hidden-reasoning delta
   advances the injected mock clock by 6s, so the cumulative
   thinking-only span crosses the 10s idle budget on the third delta —
   the exact condition the deleted thinking-only wall-clock cutoff used
   to abort on (TimeoutError{Stream_idle Streaming_thinking}, then MASC
   retried and re-killed the round, losing the turn). Inter-event gaps
   (6s) stay under the 10s idle deadline, so the line-idle timer must
   not fire either: the stream must finalize [Ok] with the answer. *)
let test_complete_stream_long_thinking_is_not_cut_off () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let mock_clock = Eio_mock.Clock.make () in
    let url =
      start_raw_sse_server
        ~sw
        ~net:env#net
        ~clock:env#clock
        (anthropic_thinking_then_answer_frames ~frame_gap_s:0.01)
    in
    let config = make_config url in
    let mock_now = ref 0.0 in
    let on_event = function
      | Types.ContentBlockDelta { delta = (Types.ThinkingDelta _ | Types.ThinkingSnapshot _); _ } ->
        mock_now := !mock_now +. 6.0;
        Eio_mock.Clock.set_time mock_clock !mock_now
      | _ -> ()
    in
    match
      (Complete.complete_stream
        ~sw
        ~net:env#net
        ~clock:mock_clock
        ~stream_idle_timeout_s:10.0
        ~config
        ~messages
        ~on_event
        ()).Llm_provider.Completion_outcome.result
    with
    | Ok resp ->
      check string "text" "answer" (text_of_response resp);
      Eio.Switch.fail sw Exit
    | Error err ->
      fail
        (Printf.sprintf
           "long thinking must stream to completion, got %s"
           (match err with
            | Http_client.NetworkError { message; _ }
            | Http_client.Connect_failed { message; _ }
            | Http_client.TimeoutError { message; _ } -> message
            | Http_client.HttpError { code; _ } -> Printf.sprintf "HTTP %d" code
            | Http_client.AcceptRejected { reason } -> reason
            | Http_client.ProviderTerminal { message; _ } -> message
            | Http_client.ProviderFailure { message; _ } -> message))
  with
  | Exit -> ()
;;

let omitted_idle_test_case ~transport_arm ~kind ~request_path ~content_type ~body () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let mock_clock = Eio_mock.Clock.make () in
    let connected, resolve_connected = Eio.Promise.create () in
    let release_body, resolve_release_body = Eio.Promise.create () in
    let url =
      start_clock_jump_stream_server ~sw ~net:env#net ~release_body ~content_type body
    in
    let config =
      Provider_config.make
        ~kind
        ~model_id:"test-model"
        ~base_url:url
        ~request_path
        ~temperature:0.0
        ~max_tokens:100
        ()
    in
    let transport =
      if transport_arm
      then Some (Complete.make_http_transport ~clock:mock_clock ~sw ~net:env#net ())
      else None
    in
    Eio.Fiber.fork ~sw (fun () ->
      Eio.Promise.await connected;
      Eio.Fiber.yield ();
      Eio_mock.Clock.set_time mock_clock removed_provider_idle_defaults_upper_bound_s;
      Eio.Fiber.yield ();
      Eio.Promise.resolve resolve_release_body ());
    match
      Eio.Time.with_timeout_exn env#clock 5.0 (fun () ->
        (Complete.complete_stream
          ~sw
          ~net:env#net
          ~clock:mock_clock
          ?transport
          ~config
          ~messages
          ~on_event:(function
            | Types.Connected -> Eio.Promise.resolve resolve_connected ()
            | _ -> ())
          ()).Llm_provider.Completion_outcome.result)
    with
    | Ok resp ->
      check string "text" "default-disabled" (text_of_response resp);
      Eio.Switch.fail sw Exit
    | Error _ -> fail "omitted stream idle timeout must remain disabled"
    | exception Eio.Time.Timeout -> fail "clock-jump fixture did not terminate"
  with
  | Exit -> ()
;;

let test_anthropic_omitted_idle_has_no_provider_default =
  omitted_idle_test_case
    ~transport_arm:false
    ~kind:Provider_config.Anthropic
    ~request_path:"/v1/messages"
    ~content_type:"text/event-stream"
    ~body:(anthropic_sse_response "default-disabled")
;;

let test_ollama_omitted_idle_has_no_provider_default =
  omitted_idle_test_case
    ~transport_arm:false
    ~kind:Provider_config.Ollama
    ~request_path:"/api/chat"
    ~content_type:"application/x-ndjson"
    ~body:
      "{\"model\":\"test-model\",\"message\":{\"role\":\"assistant\",\"content\":\"default-disabled\"},\"done\":true,\"done_reason\":\"stop\",\"prompt_eval_count\":10,\"eval_count\":5}\n"
;;

let test_transport_anthropic_omitted_idle_has_no_provider_default =
  omitted_idle_test_case
    ~transport_arm:true
    ~kind:Provider_config.Anthropic
    ~request_path:"/v1/messages"
    ~content_type:"text/event-stream"
    ~body:(anthropic_sse_response "default-disabled")
;;

let test_clock_jump_fixture_fires_explicit_idle_timeout () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let mock_clock = Eio_mock.Clock.make () in
    let connected, resolve_connected = Eio.Promise.create () in
    let release_body, resolve_release_body = Eio.Promise.create () in
    let url =
      start_clock_jump_stream_server
        ~sw
        ~net:env#net
        ~release_body
        ~content_type:"text/event-stream"
        (anthropic_sse_response "too-late")
    in
    let config = make_config url in
    Eio.Fiber.fork ~sw (fun () ->
      Eio.Promise.await connected;
      Eio.Fiber.yield ();
      Eio_mock.Clock.set_time mock_clock removed_provider_idle_defaults_upper_bound_s;
      Eio.Fiber.yield ();
      Eio.Promise.resolve resolve_release_body ());
    match
      Eio.Time.with_timeout_exn env#clock 5.0 (fun () ->
        (Complete.complete_stream
          ~sw
          ~net:env#net
          ~clock:mock_clock
          ~stream_idle_timeout_s:600.0
          ~config
          ~messages
          ~on_event:(function
            | Types.Connected -> Eio.Promise.resolve resolve_connected ()
            | _ -> ())
          ()).Llm_provider.Completion_outcome.result)
    with
    | Error (Http_client.TimeoutError { phase = Http_client.First_token; _ }) ->
      Eio.Switch.fail sw Exit
    | Ok _ -> fail "explicit idle timeout must fire across the clock jump"
    | Error _ -> fail "expected typed first-token timeout"
    | exception Eio.Time.Timeout -> fail "clock-jump fixture did not terminate"
  with
  | Exit -> ()
;;

let test_complete_stream_metrics route () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let url =
      start_sse_server ~sw ~net:env#net (anthropic_sse_response "streamed text")
    in
    let config = make_config url in
    let transport =
      match route with
      | `Direct -> None
      | `Injected -> Some (Complete.make_http_transport ~sw ~net:env#net ())
      | `Forwarded ->
        let http = Complete.make_http_transport ~sw ~net:env#net () in
        (* The worker predates the caller's dispatch and fiber bindings. *)
        let work, submit = Eio.Promise.create () in
        let result = Eio.Fiber.fork_promise ~sw (fun () -> (Eio.Promise.await work) ()) in
        Some { http with invoke_stream = (fun ?on_telemetry ~on_event request ->
          Eio.Promise.resolve submit (fun () -> http.invoke_stream ?on_telemetry ~on_event request);
          Eio.Promise.await_exn result) }
    in
    let previous = Metrics.get_global () in
    let global_calls = ref 0 in
    Eio.Switch.on_release sw (fun () -> Metrics.set_global previous);
    Metrics.set_global
      { Metrics.noop with
        on_request_start = (fun ~provider:_ ~model_id:_ -> incr global_calls)
      ; on_token_usage = (fun _ -> incr global_calls)
      ; on_streaming_first_chunk =
          (fun ~provider:_ ~model_id:_ ~ttfrc_ms:_ -> incr global_calls)
      ; on_streaming_chunk =
          (fun ~provider:_ ~model_id:_ ~chunk_index:_ ~inter_chunk_ms:_ ->
            incr global_calls)
      };
    let counts = ref [] and statuses = ref [] in
    let on_telemetry = function
      | Telemetry_event.Streaming_summary { chunk_count; _ } -> counts := chunk_count :: !counts
      | _ -> ()
    in
    let first_chunks = ref [] in
    let inter_chunks = ref [] in
    let metrics : Metrics.t =
      { Metrics.noop with
        on_http_status = (fun ~provider:_ ~model_id:_ ~status -> statuses := status :: !statuses)
      ; on_streaming_first_chunk =
          (fun ~provider ~model_id ~ttfrc_ms ->
            first_chunks := (provider, model_id, ttfrc_ms) :: !first_chunks)
      ; on_streaming_chunk =
          (fun ~provider ~model_id ~chunk_index ~inter_chunk_ms ->
            inter_chunks
            := (provider, model_id, chunk_index, inter_chunk_ms) :: !inter_chunks)
      }
    in
    let on_event _evt = () in
    match
      (Complete.complete_stream ~sw ~net:env#net ?transport ~config ~messages
         ~on_event ~on_telemetry ~metrics ()).Llm_provider.Completion_outcome.result
    with
    | Ok _ ->
      check int "first chunk count" 1 (List.length !first_chunks);
      (match !first_chunks with
       | [ (provider, model_id, ttfrc_ms) ] ->
         check string "provider" "anthropic" provider;
         check string "model_id" "test-model" model_id;
         check bool "ttfrc non-negative" true (ttfrc_ms >= 0.0)
       | _ -> fail "expected one first chunk");
      check (list int) "one HTTP exchange" [ 200 ] !statuses;
      let count =
        match !counts with
        | [ n ] when n > 1 -> n
        | _ -> fail "expected one multi-chunk stream summary"
      in
      check (list int) "one gap per successive dispatch"
        (List.init (count - 1) succ)
        (List.rev_map (fun (_, _, index, _) -> index) !inter_chunks);
      check int "no cross-talk with global sink"
        0 !global_calls;
      List.iter
        (fun (provider, model_id, chunk_index, inter_chunk_ms) ->
           check string "inter provider" "anthropic" provider;
           check string "inter model_id" "test-model" model_id;
           check bool "chunk_index non-negative" true (chunk_index >= 0);
           check bool "inter chunk non-negative" true (inter_chunk_ms >= 0.0))
        !inter_chunks;
      Eio.Switch.fail sw Exit
    | Error _ -> fail "expected Ok"
  with
  | Exit -> ()
;;

let exercise_gap_summary ~extra check_summary () =
  Eio_main.run @@ fun env ->
  try
    Eio.Switch.run @@ fun sw ->
    let clock = Eio_mock.Clock.make () in
    Eio_mock.Clock.set_time clock 10.;
    let next =
      "event: content_block_delta\n"
      ^ {|data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"x"}}|}
      ^ "\n\n"
    in
    let body =
      anthropic_sse_response "x"
      |> String.split_on_char '\n'
      |> List.map (function
           | "event: content_block_stop" as stop ->
             String.concat "" (List.init extra (fun _ -> next)) ^ stop
           | line -> line)
      |> String.concat "\n"
    in
    let url = start_sse_server ~sw ~net:env#net body in
    let intervals = ref [] and summaries = ref [] and events = ref 0 in
    let metrics : Metrics.t =
      { Metrics.noop with on_streaming_chunk =
          (fun ~provider:_ ~model_id:_ ~chunk_index:_ ~inter_chunk_ms ->
             intervals := inter_chunk_ms :: !intervals) }
    in
    let on_event = function
      | Types.Connected -> ()
      | _ ->
        incr events;
        let step = float_of_int !events /. (float_of_int (extra + 1) ** 2.) in
        Eio_mock.Clock.set_time clock (Eio.Time.now clock +. step)
    in
    let on_telemetry = function
      | Telemetry_event.Streaming_summary _ as event -> summaries := event :: !summaries
      | _ -> ()
    in
    let outcome =
      Complete.complete_stream ~sw ~net:env#net ~clock ~config:(make_config url)
        ~messages ~metrics ~on_telemetry ~on_event ()
    in
    (match outcome.result with
     | Ok response -> check int "all content delivered" (extra + 1)
         (String.length (Types.text_of_response response))
     | Error _ -> fail "stream failed");
    (match !summaries with
     | [event] -> check_summary (Array.of_list !intervals) event
     | _ -> fail "expected one lifecycle summary");
    Eio.Switch.fail sw Exit
  with Exit -> ()
;;

let test_exact_gap_summary =
  exercise_gap_summary ~extra:35 (fun intervals -> function
    | Telemetry_event.Streaming_summary s ->
      let n = Array.length intervals in
      check int "one observation per adjacent dispatch" (s.chunk_count - 1) n;
      let population = Option.get s.inter_chunk_population in
      check (pair int int) "all gaps retained" (n, n) (population.measured, population.retained);
      Array.sort Float.compare intervals;
      let interval = option (float 0.) in
      check interval "upper median" (Some intervals.(n / 2)) s.inter_chunk_ms_p50;
      check interval "strict p95" (Some intervals.(n * 95 / 100)) s.inter_chunk_ms_p95;
      check interval "maximum" (Some intervals.(n - 1)) s.inter_chunk_ms_max
    | _ -> fail "wrong lifecycle event")
;;

let test_sampled_gap_summary discarded =
  let capacity = Telemetry_event.stream_gap_capacity in
  let fixture_events =
    anthropic_sse_response "x" |> String.split_on_char '\n'
    |> List.filter (String.starts_with ~prefix:"event:") |> List.length
  in
  let extra = capacity + discarded + 1 - fixture_events in
  exercise_gap_summary ~extra (fun intervals -> function
    | Telemetry_event.Streaming_summary s as event ->
      let population = Option.get s.inter_chunk_population in
      check int "dispatch intervals" (capacity + discarded) (Array.length intervals);
      check (pair int int) "measured population and bounded sample"
        (Array.length intervals, capacity) (population.measured, population.retained);
      Array.sort Float.compare intervals;
      (* Removing d elements can only move a retained rank k to a full
         population position in [k, k+d], regardless of which draws won. *)
      let check_rank label k value =
        let v = Option.get value in
        check bool label true (intervals.(k) <= v && v <= intervals.(k + discarded)
                               && Array.mem v intervals)
      in
      check_rank "sample median" (capacity / 2) s.inter_chunk_ms_p50;
      check_rank "sample p95" (95 * capacity / 100) s.inter_chunk_ms_p95;
      check (option (float 0.)) "whole-stream peak"
        (Some (Array.fold_left Float.max 0. intervals)) s.inter_chunk_ms_max;
      let replay = Telemetry_event.of_yojson (Telemetry_event.to_yojson event) in
      check bool "sampled summary replays" true (replay = Ok event)
    | _ -> fail "wrong lifecycle event")
;;

let test_stream_clock_discontinuity scenario () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let clock = Eio_mock.Clock.make () in
    let tick time = Eio_mock.Clock.set_time clock time in
    tick 10.;
    let body = anthropic_sse_response "first" in
    let body =
      match scenario with
      | `Missing_first ->
        let next =
          "event: content_block_delta\n"
          ^ {|data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"second"}}|}
          ^ "\n\n"
        in
        String.split_on_char '\n' body
        |> List.map (function "event: content_block_stop" as stop -> next ^ stop | line -> line)
        |> String.concat "\n"
      | `Backwards | `Recovery -> body
    in
    let on_request () = tick (match scenario with `Missing_first -> 9. | _ -> 12.) in
    let url = start_sse_server ~sw ~net:env#net ~on_request body in
    let samples = ref [] and summary = ref None in
    let metrics : Metrics.t =
      { Metrics.noop with
        on_streaming_chunk = (fun ~provider:_ ~model_id:_ ~chunk_index ~inter_chunk_ms ->
          samples := (chunk_index, inter_chunk_ms) :: !samples) }
    in
    let on_event = function
      | Types.Connected -> ()
      | event ->
        (match scenario, event with
         | `Recovery, Types.MessageStart _ -> tick 11.
         | `Recovery, Types.ContentBlockStart _ -> tick 11.5
         | `Backwards, _ -> tick (10. +. ((Eio.Time.now clock -. 10.) /. 2.))
         | `Missing_first, Types.ContentBlockDelta _ -> tick 11.
         | _ -> ())
    in
    let on_telemetry = function
      | Telemetry_event.Streaming_summary
          { chunk_count; ttft_ms; prefill_ms; inter_chunk_ms_p50; inter_chunk_ms_p95
          ; inter_chunk_ms_max; inter_chunk_population; _ } ->
        summary := Some (chunk_count, inter_chunk_population, ttft_ms, prefill_ms, inter_chunk_ms_p50,
          inter_chunk_ms_p95, inter_chunk_ms_max)
      | _ -> ()
    in
    let outcome =
      Complete.complete_stream ~sw ~net:env#net ~clock ~config:(make_config url)
        ~messages ~metrics ~on_telemetry ~on_event ()
    in
    let response = match outcome.result with Ok value -> value | Error _ -> fail "stream failed" in
    let count, population, ttft, prefill, p50, p95, maximum = Option.get !summary in
    let interval = option (float 0.) in
    let valid_gaps =
      List.filter_map
        (fun (_, gap_ms) ->
           if Result.is_ok (Metrics.Duration.of_ms gap_ms) then Some gap_ms else None)
        !samples
    in
    let valid_gap_count = List.length valid_gaps in
    let population = Option.get population in
    check (pair int int) "usable adjacent observations agree with metrics"
      (valid_gap_count, valid_gap_count)
      (population.measured, population.retained);
    (match scenario with
     | `Backwards ->
       check bool "multiple events" true (count > 1);
       check int "one diagnostic per invalid pair" (count - 1) (List.length !samples);
       check int "no valid gaps" 0 valid_gap_count;
       check (triple interval interval interval) "no quantiles"
         (None, None, None) (p50, p95, maximum)
     | `Recovery ->
       check (list (pair int (float 0.))) "raw intervals include the clock regression"
         ((1, -1000.) :: List.init (count - 2) (fun i -> i + 2, if i = 0 then 500. else 0.))
         (List.rev !samples);
       check int "the negative interval does not count" (count - 2) valid_gap_count;
       check (float 0.) "only one valid gap has a length" 500.
         (List.fold_left ( +. ) 0. valid_gaps);
       check interval "maximum valid gap" (Some 500.) maximum
     | `Missing_first ->
       check string "both deltas" "firstsecond" (Types.text_of_response response);
       check interval "first token unavailable" None ttft;
       check interval "prefill unavailable" None prefill);
    Eio.Switch.fail sw Exit
  with Exit -> ()
;;

let test_complete_stream_unknown_latency_stays_unknown () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let url =
      start_sse_server ~sw ~net:env#net (anthropic_sse_response "streamed text")
    in
    let config = make_config url in
    let telemetry_events = ref [] in
    let first_chunk_metrics = ref 0 in
    let inter_chunk_metrics = ref 0 in
    let status_calls = ref [] in
    let metrics : Metrics.t =
      { Metrics.noop with
        on_streaming_first_chunk =
          (fun ~provider:_ ~model_id:_ ~ttfrc_ms:_ -> incr first_chunk_metrics)
      ; on_streaming_chunk =
          (fun ~provider:_ ~model_id:_ ~chunk_index:_ ~inter_chunk_ms:_ ->
            incr inter_chunk_metrics)
      ; on_http_status =
          (fun ~provider ~model_id ~status ->
            status_calls := (provider, model_id, status) :: !status_calls)
      }
    in
    let result =
      Complete_stream.complete_stream_http
        ~sw
        ~net:env#net
        ~latency_counter:Complete_common.Unknown_latency
        ~on_telemetry:(fun evt -> telemetry_events := evt :: !telemetry_events)
        ~metrics
        ~config
        ~messages
        ~tools:[]
        ~on_event:(fun _evt -> ())
        ()
      |> fun outcome -> outcome.Completion_outcome.result
    in
    (match result with
     | Ok resp ->
       (match resp.telemetry with
        | Some t ->
          check (option int) "response latency unknown" None t.request_latency_ms;
          check (option (float 0.001)) "response ttfrc unknown" None t.ttfrc_ms
        | None -> fail "expected response telemetry")
     | Error _ -> fail "expected Ok");
    let first_chunk =
      List.find_map
        (function
          | Telemetry_event.Streaming_first_chunk r -> Some r.ttfrc_ms
          | _ -> None)
        !telemetry_events
    in
    let summary =
      List.find_map
        (function
          | Telemetry_event.Streaming_summary
              { total_ms; inter_chunk_ms_p50; inter_chunk_ms_p95; inter_chunk_ms_max; _ }
            -> Some (total_ms, inter_chunk_ms_p50, inter_chunk_ms_p95, inter_chunk_ms_max)
          | _ -> None)
        !telemetry_events
    in
    check
      (option (option (float 0.001)))
      "first chunk latency event"
      (Some None)
      first_chunk;
    (match summary with
     | Some (total_ms, inter_chunk_ms_p50, inter_chunk_ms_p95, inter_chunk_ms_max) ->
       check (option (float 0.001)) "summary total unknown" None total_ms;
       check (option (float 0.001)) "summary p50 unknown" None inter_chunk_ms_p50;
       check (option (float 0.001)) "summary p95 unknown" None inter_chunk_ms_p95;
       check (option (float 0.001)) "summary max unknown" None inter_chunk_ms_max
     | None -> fail "expected streaming summary");
    check int "first chunk metrics skipped" 0 !first_chunk_metrics;
    check int "inter chunk metrics skipped" 0 !inter_chunk_metrics;
    (match !status_calls with
     | [ ("anthropic", "test-model", 200) ] -> ()
     | [ (_, _, status) ] -> fail (Printf.sprintf "expected 200, got %d" status)
     | _ -> fail "expected exactly one streaming status call");
    Eio.Switch.fail sw Exit
  with
  | Exit -> ()
;;

(* Agent Core contract: drive the [Some t] transport dispatch arm. The high-level
   [stream_idle_timeout_s] must reach [read_sse] via the request-borne carrier field on
   [Llm_transport.completion_request]; pre-F1 the dispatch dropped it and a
   first-token stall hung until an external watchdog. The sibling idle-timeout
   tests above call [complete_stream] WITHOUT [~transport] (the [None] arm,
   which always armed idle), so they pass even with the dispatch drop — this one
   guards the transport arm specifically. *)
let test_complete_stream_transport_arm_idle_timeout () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let url =
      start_raw_sse_server
        ~sw
        ~net:env#net
        ~clock:env#clock
        [ 0.15, anthropic_sse_frame_message_start
        ; 0.0, anthropic_sse_frame_content_block_start
        ; 0.0, anthropic_sse_frame_delta "late"
        ; 0.0, anthropic_sse_frame_stop
        ]
    in
    let config = make_config url in
    (* The request-borne deadline is the sole idle-timeout source. *)
    let transport = Complete.make_http_transport ~clock:env#clock ~sw ~net:env#net () in
    match
      (Complete.complete_stream
        ~sw
        ~net:env#net
        ~clock:env#clock
        ~stream_idle_timeout_s:0.03
        ~transport
        ~config
        ~messages
        ~on_event:(fun _ -> ())
        ()).Llm_provider.Completion_outcome.result
    with
    | Error (Http_client.TimeoutError { phase = Http_client.First_token; _ }) ->
      Eio.Switch.fail sw Exit
    | Ok _ -> fail "expected idle timeout via the Some-t dispatch — carrier dropped?"
    | Error _ -> fail "expected TimeoutError{phase=First_token} via the transport arm"
  with
  | Exit -> ()
;;

(* ── complete: body_timeout_s ─────────────────────────── *)

let test_complete_body_timeout_fires () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    (* Server delays response by 2.0s; caller deadline 0.3s must fire first
       and produce TimeoutError{phase=Non_streaming_body} with a body-deadline message. *)
    let url =
      start_mock_server
        ~sw
        ~net:env#net
        ~clock:env#clock
        ~delay_sec:2.0
        (anthropic_response "should not arrive")
    in
    let config = make_config url in
    let t0 = Unix.gettimeofday () in
    (match
       (Complete.complete
         ~sw
         ~net:env#net
         ~clock:env#clock
         ~config
         ~messages
         ~body_timeout_s:0.3
         ()).Llm_provider.Completion_outcome.result
     with
     | Ok _ -> fail "expected Error (body_timeout_s should have fired)"
     | Error
         (Http_client.TimeoutError { phase = Http_client.Non_streaming_body; message }) ->
       let elapsed = Unix.gettimeofday () -. t0 in
       check bool "fires under server delay" true (elapsed < 1.5);
       check
         bool
         "message identifies the configured body deadline"
         true
         (String.starts_with ~prefix:"body_timeout_s deadline exceeded after 0.3s" message);
       check
         bool
         "message identifies the non-streaming request"
         true
         (Agent_core_strings.contains_substring
            ~needle:"Complete.complete non-streaming path" ~haystack:message)
     | Error _ ->
       fail "unexpected error variant (expected TimeoutError{phase=Non_streaming_body})");
    Eio.Switch.fail sw Exit
  with
  | Exit -> ()
;;

let test_complete_body_timeout_does_not_fire_on_fast_response () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    (* No server delay; generous body_timeout_s must not interfere. *)
    let url = start_mock_server ~sw ~net:env#net (anthropic_response "fast response") in
    let config = make_config url in
    (match
       (Complete.complete
         ~sw
         ~net:env#net
         ~clock:env#clock
         ~config
         ~messages
         ~body_timeout_s:60.0
         ()).Llm_provider.Completion_outcome.result
     with
     | Ok resp ->
       let text =
         List.filter_map
           (function
             | Llm_provider.Types.Text s -> Some s
             | _ -> None)
           resp.content
         |> String.concat ""
       in
       check string "text" "fast response" text
     | Error _ -> fail "unexpected error on fast path with body_timeout_s set");
    Eio.Switch.fail sw Exit
  with
  | Exit -> ()
;;

let test_complete_sync_uses_only_outer_body_timeout () =
  Eio_main.run
  @@ fun env ->
  let exercise ~delay_s ~expect_timeout =
    try
      Eio.Time.with_timeout_exn env#clock 5.0
      @@ fun () ->
      Eio.Switch.run
      @@ fun sw ->
      let clock = Eio_mock.Clock.make () in
      let headers, record_headers = Eio.Promise.create () in
      let release_body, send_body = Eio.Promise.create () in
      let body = anthropic_response "slow body" in
      let url =
        start_controlled_body_server
          ~sw
          ~net:env#net
          ~content_type:"application/json"
          ~content_length:(String.length body)
          (fun flow ->
            Eio.Promise.await release_body;
            Eio.Flow.copy_string body flow)
      in
      let config = { (make_config url) with connect_timeout_s = Some 0.02 } in
      let observer =
        Http_request_observer.create (fun { Http_request_observer.phase; _ } ->
          (match phase with
           | Response_headers_received { status } -> Eio.Promise.resolve record_headers status
           | Client_entered _ | Dispatch_entered | Client_finished _ -> ());
          Ok ())
      in
      Eio.Fiber.fork ~sw (fun () ->
        check int "received headers before advancing time" 200 (Eio.Promise.await headers);
        Eio.Fiber.yield ();
        Eio_mock.Clock.set_time clock delay_s;
        Eio.Fiber.yield ();
        if not expect_timeout then Eio.Promise.resolve send_body ());
      let outcome =
        Http_request_observer.with_observer observer (fun () ->
          Complete.complete ~sw ~net:env#net ~clock ~config ~messages ~body_timeout_s:0.5 ())
      in
      (match outcome.Llm_provider.Completion_outcome.result with
       | Ok response when not expect_timeout ->
         check string "body" "slow body" (text_of_response response)
       | Ok _ -> fail "received a body past its deadline"
       | Error (Http_client.TimeoutError { phase = Http_client.Non_streaming_body; _ })
         when expect_timeout -> ()
       | Error error ->
         fail (Llm_provider.Error.to_string (Llm_provider.Error.of_http_error error)));
      Eio.Switch.fail sw Exit
    with
    | Exit -> ()
  in
  exercise ~delay_s:0.08 ~expect_timeout:false;
  exercise ~delay_s:0.51 ~expect_timeout:true
;;

let test_complete_body_timeout_without_clock_rejected_before_request () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let request_count = ref 0 in
    let url =
      start_mock_server
        ~sw
        ~net:env#net
        ~on_request:(fun () -> incr request_count)
        (anthropic_response "must not arrive")
    in
    let config = make_config url in
    (match
       (Complete.complete ~sw ~net:env#net ~config ~messages ~body_timeout_s:60.0 ()).Llm_provider.Completion_outcome.result
     with
     | Error (Http_client.AcceptRejected _) ->
       check int "request rejected before HTTP I/O" 0 !request_count
     | Ok _ -> fail "expected AcceptRejected for body_timeout_s without clock"
     | Error _ -> fail "expected typed AcceptRejected for body_timeout_s without clock");
    Eio.Switch.fail sw Exit
  with
  | Exit -> ()
;;

let test_complete_body_timeout_requires_finite_positive_value_before_request () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let request_count = ref 0 in
    let url =
      start_mock_server
        ~sw
        ~net:env#net
        ~on_request:(fun () -> incr request_count)
        (anthropic_response "positive timeout")
    in
    let config = make_config url in
    let invalid_cases =
      [ "zero", 0.0
      ; "negative", -1.0
      ; "nan", Float.nan
      ; "positive infinity", Float.infinity
      ; "negative infinity", Float.neg_infinity
      ]
    in
    List.iter
      (fun (label, body_timeout_s) ->
         match
           (Complete.complete
             ~sw
             ~net:env#net
             ~clock:env#clock
             ~config
             ~messages
             ~body_timeout_s
             ()).Llm_provider.Completion_outcome.result
         with
         | Error (Http_client.AcceptRejected _) ->
           check int (label ^ " rejected before HTTP I/O") 0 !request_count
         | Ok _ -> failf "%s timeout was accepted" label
         | Error _ -> failf "%s timeout returned the wrong typed error" label)
      invalid_cases;
    (match
       (Complete.complete
         ~sw
         ~net:env#net
         ~clock:env#clock
         ~config
         ~messages
         ~body_timeout_s:60.0
         ()).Llm_provider.Completion_outcome.result
     with
     | Ok resp ->
       let text =
         List.filter_map
           (function
             | Llm_provider.Types.Text value -> Some value
             | _ -> None)
           resp.content
         |> String.concat ""
       in
       check string "positive timeout response" "positive timeout" text;
       check int "positive timeout performs one request" 1 !request_count
     | Error _ -> fail "positive timeout was rejected");
    Eio.Switch.fail sw Exit
  with
  | Exit -> ()
;;

let test_complete_without_body_timeout_or_clock_succeeds () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let url = start_mock_server ~sw ~net:env#net (anthropic_response "unbounded") in
    let config = make_config url in
    (match (Complete.complete ~sw ~net:env#net ~config ~messages ()).Llm_provider.Completion_outcome.result with
     | Ok resp ->
       let text =
         List.filter_map
           (function
             | Llm_provider.Types.Text value -> Some value
             | _ -> None)
           resp.content
         |> String.concat ""
       in
       check string "no-timeout response" "unbounded" text
     | Error _ -> fail "no timeout and no clock must preserve unbounded HTTP behavior");
    Eio.Switch.fail sw Exit
  with
  | Exit -> ()
;;

let test_complete_injected_transport_without_timeout_is_unbounded () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let calls = ref 0 in
  let response = mock_transport_response "injected unbounded" in
  let transport =
    { (make_transport (Ok response)) with
      invoke_sync =
        (fun _ ->
          incr calls;
          Completion_outcome.external_unobserved
            { Llm_transport.response = Ok response; latency_ms = Some 1 })
    }
  in
  match
    (Complete.complete ~sw ~net:env#net ~transport ~config:(make_config "") ~messages ()).Llm_provider.Completion_outcome.result
  with
  | Ok resp ->
    check
      string
      "unbounded injected response"
      "injected unbounded"
      (text_of_response resp);
    check int "unbounded injected call count" 1 !calls
  | Error _ -> fail "injected transport without body_timeout_s was rejected"
;;

let test_complete_injected_transport_rejects_invalid_deadlines_before_call () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let calls = ref 0 in
  let response = mock_transport_response "must not run" in
  let transport =
    { (make_transport (Ok response)) with
      invoke_sync =
        (fun _ ->
          incr calls;
          Completion_outcome.external_unobserved
            { Llm_transport.response = Ok response; latency_ms = Some 1 })
    }
  in
  let config = make_config "" in
  (match
     (Complete.complete
       ~sw
       ~net:env#net
       ~transport
       ~config
       ~messages
       ~body_timeout_s:1.0
       ()).Llm_provider.Completion_outcome.result
   with
   | Error (Http_client.AcceptRejected _) -> ()
   | Ok _ -> fail "injected timeout without clock was accepted"
   | Error _ -> fail "injected timeout without clock returned the wrong typed error");
  let invalid_cases =
    [ "zero", 0.0
    ; "negative", -1.0
    ; "nan", Float.nan
    ; "positive infinity", Float.infinity
    ; "negative infinity", Float.neg_infinity
    ]
  in
  List.iter
    (fun (label, body_timeout_s) ->
       match
         (Complete.complete
           ~sw
           ~net:env#net
           ~clock:env#clock
           ~transport
           ~config
           ~messages
           ~body_timeout_s
           ()).Llm_provider.Completion_outcome.result
       with
       | Error (Http_client.AcceptRejected _) -> ()
       | Ok _ -> failf "%s injected timeout was accepted" label
       | Error _ -> failf "%s injected timeout returned the wrong typed error" label)
    invalid_cases;
  check int "invalid deadlines call injected transport zero times" 0 !calls
;;

let test_complete_injected_transport_positive_timeout_succeeds () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let calls = ref 0 in
  let response = mock_transport_response "injected bounded" in
  let transport =
    { (make_transport (Ok response)) with
      invoke_sync =
        (fun _ ->
          incr calls;
          Completion_outcome.external_unobserved
            { Llm_transport.response = Ok response; latency_ms = Some 1 })
    }
  in
  match
    (Complete.complete
      ~sw
      ~net:env#net
      ~clock:env#clock
      ~transport
      ~config:(make_config "")
      ~messages
      ~body_timeout_s:1.0
      ()).Llm_provider.Completion_outcome.result
  with
  | Ok resp ->
    check string "bounded injected response" "injected bounded" (text_of_response resp);
    check int "bounded injected call count" 1 !calls
  | Error _ -> fail "positive injected body_timeout_s was rejected"
;;

let test_complete_injected_transport_timeout_is_typed () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let observed = ref [] in
  let metrics : Metrics.t =
    { Metrics.noop with on_http_status = (fun ~provider:_ ~model_id:_ ~status ->
        observed := status :: !observed) }
  in
  let calls = ref 0 in
  let response = mock_transport_response "must time out" in
  let transport =
    { (make_transport (Ok response)) with
      invoke_sync =
        (fun request ->
          incr calls;
          Option.iter
            (fun emit -> emit ~provider:"anthropic" ~model_id:"test-model" ~status:200)
            request.observe_http_status;
          Eio.Time.sleep env#clock 1.0;
          Completion_outcome.external_unobserved
            { Llm_transport.response = Ok response; latency_ms = Some 1 })
    }
  in
  match
    (Complete.complete
      ~sw
      ~net:env#net
      ~clock:env#clock
      ~transport ~metrics
      ~config:(make_config "")
      ~messages
      ~body_timeout_s:0.01
      ()).Llm_provider.Completion_outcome.result
  with
  | Error (Http_client.TimeoutError { phase = Http_client.Non_streaming_body; message })
    ->
    check
      string
      "injected timeout message preserves exact caller deadline"
      "body_timeout_s deadline exceeded after 0.01s (Complete.complete injected sync \
       transport)"
      message;
    check int "expired injected transport call count" 1 !calls;
    check (list int) "headers observed before body expiry" [ 200 ] !observed
  | Ok _ -> fail "slow injected transport escaped body_timeout_s"
  | Error _ -> fail "injected expiry returned the wrong typed error"
;;

let test_complete_injected_transport_inner_timeout_is_not_relabelled () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let calls = ref 0 in
  let response = mock_transport_response "must raise" in
  let transport =
    { (make_transport (Ok response)) with
      invoke_sync =
        (fun _ ->
          incr calls;
          raise Eio.Time.Timeout)
    }
  in
  let propagated =
    try
      ignore
        ((Complete.complete
           ~sw
           ~net:env#net
           ~clock:env#clock
           ~transport
           ~config:(make_config "")
           ~messages
           ~body_timeout_s:1.0
           ())).Llm_provider.Completion_outcome.result;
      false
    with
    | Eio.Time.Timeout -> true
  in
  check bool "transport-owned timeout exception propagates" true propagated;
  check int "inner timeout transport call count" 1 !calls
;;

let test_complete_deadline_preflight_precedes_cache_hit () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let cache_reads = ref 0 in
  let observations = ref 0 in
  let response = mock_transport_response "cached" in
  let cache : Cache.t =
    { get =
        (fun ~key:_ ->
          incr cache_reads;
          Some (Cache.response_to_json response))
    ; set = (fun ~key:_ ~ttl_sec:_ _ -> ())
    }
  in
  match
    (Complete.complete
      ~sw
      ~net:env#net
      ~config:(make_config "")
      ~messages
      ~cache
      ~body_timeout_s:1.0
      ~request_wire_observer:(fun _ -> incr observations; Ok ())
      ()).Llm_provider.Completion_outcome.result
  with
  | Error (Http_client.AcceptRejected _) ->
    check int "deadline preflight precedes cache lookup" 0 !cache_reads;
    check int "deadline preflight precedes dispatch observation" 0 !observations
  | Ok _ -> fail "cache hit silently bypassed invalid deadline contract"
  | Error _ -> fail "cache preflight returned the wrong typed error"
;;

let check_accept_rejected ~label ~needle = function
  | Error (Http_client.AcceptRejected { reason }) ->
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
      ((Complete.complete ~sw ~net:env#net ~config ~messages ())).Llm_provider.Completion_outcome.result;
    check_accept_rejected
      ~label:"stream unsupported reasoning effort"
      ~needle:"does not accept reasoning effort"
      ((Complete.complete_stream
         ~sw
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
      ((Complete.complete ~sw ~net:env#net ~config ~messages ())).Llm_provider.Completion_outcome.result;
    check_accept_rejected
      ~label:"stream missing Anthropic output ceiling"
      ~needle:"requires max_tokens"
      ((Complete.complete_stream
         ~sw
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
        (Complete.complete_stream ~sw ~net:env#net ~config ~messages:history
          ~on_event:(fun _ -> ()) ()).Llm_provider.Completion_outcome.result
      else (Complete.complete ~sw ~net:env#net ~config ~messages:history ()).Llm_provider.Completion_outcome.result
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
        (Complete.complete_stream ~sw ~net:env#net ~config ~messages:history
          ~on_event:(fun _ -> ()) ()).Llm_provider.Completion_outcome.result
      else (Complete.complete ~sw ~net:env#net ~config ~messages:history ()).Llm_provider.Completion_outcome.result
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
        let result = if stream then (Complete.complete_stream ~sw ~net:env#net ~config ~messages
          ~on_event:(fun _ -> ()) ()).Llm_provider.Completion_outcome.result else (Complete.complete ~sw ~net:env#net ~config ~messages ()).Llm_provider.Completion_outcome.result in
        match result with
        | Error (Http_client.AcceptRejected { reason }) ->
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
        let cache : Cache.t = {
          get=(fun ~key:_ -> fail "refreshable account must not read a static response cache");
          set=(fun ~key:_ ~ttl_sec:_ _ -> fail "refreshable account must not populate a static response cache") } in
        let http_events = ref [] in
        let http_observer = Http_request_observer.create (fun event -> http_events := event :: !http_events; Ok ()) in
        let result = Http_request_observer.with_observer http_observer (fun () ->
          if stream then (Complete.complete_stream ~sw ~net:env#net ~config
            ~messages ~tools ~on_event:(fun _ -> ()) ()).Llm_provider.Completion_outcome.result
          else (Complete.complete ~sw ~net:env#net ~config ~messages ~tools ~cache ()).Llm_provider.Completion_outcome.result) in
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

let transport_request config observer : Llm_transport.completion_request =
  { config; messages; tools=[]; admitted_http_body=None; capture_id=None
  ; stream_metrics = Standalone_metrics
  ; observe_http_status=None
  ; observe_wire_chunk=None; request_wire_observer=observer
  ; stream_idle_timeout_s=None; first_event_timeout_s=None; body_timeout_s=None }
;;

let test_native_completion_outcome ?(public = false) ~via_transport () =
  Eio_main.run @@ fun env ->
  try Eio.Switch.run @@ fun sw ->
    List.iter (fun stream ->
      List.iter (fun succeeds ->
        List.iter (fun observer ->
          let captured = ref None in
          let url =
            if stream && succeeds then
              start_sse_server ~sw ~net:env#net ~capture_body:captured
                (anthropic_sse_response "ok")
            else start_mock_server ~sw ~net:env#net ~capture_body:captured
                ~status:(if succeeds then `OK else `Bad_request)
                (anthropic_response "ok")
          in
          let capabilities =
            { Capabilities.default_capabilities with max_output_tokens = Some 100 } in
          let config = Provider_config.make ~kind:Anthropic ~model_id:"outcome-fixture"
              ~request_path:"/v1/messages" ~base_url:url ~max_tokens:200
              ~model_capabilities_override:capabilities () in
          let response, provenance =
            if public then
              let transport = if via_transport then
                Some (Complete.make_http_transport ~sw ~net:env#net ()) else None in
              let outcome = if stream then
                Complete.complete_stream ~sw ~net:env#net ?transport
                  ?request_wire_observer:observer ~config ~messages
                  ~on_event:(fun _ -> ()) ()
              else
                Complete.complete ~sw ~net:env#net ?transport
                  ?request_wire_observer:observer ~config ~messages () in
              outcome.result, outcome.request_provenance
            else if via_transport then
              let transport = Complete.make_http_transport ~sw ~net:env#net () in
              let request = transport_request config observer in
              if stream then
                let outcome = transport.invoke_stream ~on_event:(fun _ -> ()) request in
                outcome.result, outcome.request_provenance
              else
                let outcome = transport.invoke_sync request in
                outcome.result.response, outcome.request_provenance
            else if stream then
              let outcome = Complete_stream.complete_stream_http ~sw ~net:env#net
                  ?request_wire_observer:observer ~config ~messages ~tools:[]
                  ~on_event:(fun _ -> ()) () in
              outcome.result, outcome.request_provenance
            else
              let outcome = Complete_sync.complete_http ~sw ~net:env#net
                  ?request_wire_observer:observer ~config ~messages ~tools:[] () in
              let response, _latency = outcome.result in
              response, outcome.request_provenance
          in
          (match succeeds, response with
           | true, Ok _ | false, Error (Http_client.HttpError {code=400;_}) -> ()
           | _ -> fail "native outcome changed the provider result");
          let body = match !captured with Some body -> body
            | None -> fail "peer did not receive the generation body" in
          match provenance with
          | Completion_outcome.Cache_reused _
          | Completion_outcome.Not_serialized
          | Completion_outcome.External_unobserved
          | Completion_outcome.Interrupted_unobserved -> fail "serialized evidence was lost"
          | Completion_outcome.Serialized actual ->
            check int "actual peer body length" (String.length body) actual.body_bytes;
            check string "actual peer body digest"
              Agent_core_sha256.(digest_string body |> to_hex) actual.body_sha256;
            check (option int) "caller intent retained" (Some 200)
              (Types.output_token_receipt_requested actual.output_token_receipt);
            check (option int) "actual wire decision retained"
              (Some Yojson.Safe.Util.(Yojson.Safe.from_string body |> member "max_tokens" |> to_int))
              (Types.output_token_receipt_effective actual.output_token_receipt))
          [ None
          ; Some (fun _ -> Error {Request_wire_observer.reason="observer rejected"})
          ; Some (fun _ -> raise (Invalid_argument "observer failed")) ])
        [true; false])
      [false; true];
    Eio.Switch.fail sw Exit
  with Exit -> ()
;;

(* The request body is hashed once, when its serialization is sealed. The
   pre-dispatch observation and the outcome provenance both report that one
   digest: the same string, not two equal ones computed from the body twice
   (#51560). *)
let test_request_digest_is_computed_once_for_observation_and_provenance () =
  Eio_main.run @@ fun env ->
  try Eio.Switch.run @@ fun sw ->
    List.iter (fun stream ->
      List.iter (fun admitted ->
        let captured = ref None in
        let url =
          if stream then
            start_sse_server ~sw ~net:env#net ~capture_body:captured
              (anthropic_sse_response "ok")
          else start_mock_server ~sw ~net:env#net ~capture_body:captured
              (anthropic_response "ok") in
        let config = make_config url in
        let observed = ref None in
        let request_wire_observer observation = observed := Some observation; Ok () in
        let provenance =
          if admitted then
            let serialized =
              match Complete.admit_request_body ~stream
                      (Complete.prepare_request ~config ~messages ()) with
              | Ok serialized -> serialized
              | Error _ -> fail "fixture serialization failed" in
            if stream then
              (Complete.complete_stream_serialized ~sw ~net:env#net
                 ~request_wire_observer serialized ~on_event:(fun _ -> ()) ())
                .request_provenance
            else
              (Complete.complete_serialized ~sw ~net:env#net
                 ~request_wire_observer serialized ()).request_provenance
          else if stream then
            (Complete_stream.complete_stream_http ~sw ~net:env#net
               ~request_wire_observer ~config ~messages ~tools:[]
               ~on_event:(fun _ -> ()) ()).request_provenance
          else
            (Complete_sync.complete_http ~sw ~net:env#net
               ~request_wire_observer ~config ~messages ~tools:[] ()).request_provenance
        in
        let sent = match !captured with Some body -> body
          | None -> fail "peer did not receive the generation body" in
        let observed = match !observed with Some observation -> observation
          | None -> fail "the serialization was not observed" in
        match provenance with
        | Completion_outcome.Cache_reused _
        | Completion_outcome.Not_serialized
        | Completion_outcome.External_unobserved
        | Completion_outcome.Interrupted_unobserved -> fail "serialized evidence was lost"
        | Completion_outcome.Serialized sealed ->
          let label = Printf.sprintf "stream=%b admitted=%b" stream admitted in
          check string (label ^ ": the digest is of the bytes the peer received")
            Agent_core_sha256.(digest_string sent |> to_hex) sealed.body_sha256;
          check int (label ^ ": the observation counts the bytes the peer received")
            (String.length sent) observed.body_bytes;
          check bool (label ^ ": observation and provenance hold one digest value") true
            (observed.body_sha256 == sealed.body_sha256))
        [false; true])
      [false; true];
    Eio.Switch.fail sw Exit
  with Exit -> ()
;;

let test_custom_transport_outcome () =
  let response = Ok (mock_transport_response "custom") in
  let transport = make_transport response in
  let request = transport_request (make_config "http://not-observed.invalid") None in
  let sync = transport.invoke_sync request in
  let stream = transport.invoke_stream ~on_event:(fun _ -> ()) request in
  let check_unobserved = function
    | Completion_outcome.External_unobserved -> ()
    | Completion_outcome.Cache_reused _
    | Completion_outcome.Not_serialized | Completion_outcome.Serialized _
    | Completion_outcome.Interrupted_unobserved ->
      fail "custom callback invented a native serialization fact"
  in
  check_unobserved sync.request_provenance;
  check_unobserved stream.request_provenance;
  check bool "custom sync result unchanged" true (sync.result.response = response);
  check bool "custom stream result unchanged" true (stream.result = response)
;;

let test_native_completion_before_serialization () =
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  let config = Provider_config.make ~kind:Anthropic
      ~model_id:"receipt-required-missing" ~base_url:"http://127.0.0.1:1" () in
  let check_provenance = function
    | Completion_outcome.Not_serialized -> ()
    | Completion_outcome.Cache_reused _
    | Completion_outcome.Serialized _
    | Completion_outcome.External_unobserved
    | Completion_outcome.Interrupted_unobserved -> fail "failed serializer invented a receipt"
  in
  let sync = Complete_sync.complete_http ~sw ~net:env#net
      ~config ~messages ~tools:[] () in
  check_provenance sync.request_provenance;
  (match fst sync.result with
   | Error (Http_client.AcceptRejected _) -> ()
   | Error _ | Ok _ -> fail "missing required limit must fail before dispatch");
  let stream = Complete_stream.complete_stream_http ~sw ~net:env#net
      ~config ~messages ~tools:[] ~on_event:(fun _ -> ()) () in
  check_provenance stream.request_provenance;
  match stream.result with
  | Error (Http_client.AcceptRejected _) -> ()
  | Error _ | Ok _ -> fail "missing required stream limit must fail before dispatch"
;;

let test_public_unobserved_and_preflight () =
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  let config = make_config "http://not-observed.invalid" in
  let transport = make_transport (Ok (mock_transport_response "custom")) in
  List.iter (fun stream ->
    let outcome = if stream then
      Complete.complete_stream ~sw ~net:env#net ~config ~messages ~transport
        ~on_event:(fun _ -> ()) ()
    else Complete.complete ~sw ~net:env#net ~config ~messages ~transport () in
    (match outcome.request_provenance with
     | Completion_outcome.External_unobserved -> ()
     | Completion_outcome.Not_serialized | Completion_outcome.Serialized _
     | Completion_outcome.Cache_reused _ | Completion_outcome.Interrupted_unobserved ->
       fail "public custom path invented a native receipt");
    match outcome.result with Ok _ -> () | Error _ -> fail "custom success lost")
    [false; true];
  let missing = Provider_config.make ~kind:Anthropic
    ~model_id:"receipt-required-missing" ~base_url:"http://127.0.0.1:1" () in
  List.iter (fun stream ->
    let outcome = if stream then
      Complete.complete_stream ~sw ~net:env#net ~config:missing ~messages
        ~on_event:(fun _ -> ()) ()
    else Complete.complete ~sw ~net:env#net ~config:missing ~messages () in
    (match outcome.request_provenance with
     | Completion_outcome.Not_serialized -> ()
     | Completion_outcome.Serialized _ | Completion_outcome.Cache_reused _
     | Completion_outcome.External_unobserved | Completion_outcome.Interrupted_unobserved ->
       fail "public rejection invented a receipt");
    match outcome.result with
    | Error (Http_client.AcceptRejected _) -> ()
    | Error _ | Ok _ -> fail "missing required output must reject") [false; true]
;;

let test_prepared_rejection_retains_serialization () =
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  let config = make_config "http://127.0.0.1:1" in
  let prepared = Complete.prepare_request ~config ~messages () in
  List.iter (fun stream ->
    let serialized = match Complete.admit_request_body ~stream prepared with
      | Ok request -> request
      | Error _ -> fail "fixture must admit a serialized body" in
    let outcome = if stream then
      Complete.complete_stream_serialized ~sw ~net:env#net serialized
        ~admission_timeout_s:(-1.) ~on_event:(fun _ -> ()) ()
    else
      Complete.complete_serialized ~sw ~net:env#net serialized
        ~call_timeout_s:(-1.) () in
    (match outcome.result with
     | Error (Http_client.AcceptRejected _) -> ()
     | Error _ | Ok _ -> fail "invalid declared deadline must reject before dispatch");
    match outcome.request_provenance with
    | Completion_outcome.Serialized request ->
      check bool "prepared serialization survives a pre-dispatch rejection" true
        (request.body_bytes > 0)
    | Completion_outcome.Not_serialized | Completion_outcome.Cache_reused _
    | Completion_outcome.External_unobserved | Completion_outcome.Interrupted_unobserved ->
      fail "pre-dispatch rejection discarded an existing serialized artifact")
    [false; true]
;;

let test_prepared_wrong_mode_retains_serialization () =
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  let config = make_config "http://127.0.0.1:1" in
  let prepared = Complete.prepare_request ~config ~messages () in
  List.iter (fun stream ->
    let serialized = match Complete.admit_request_body ~stream prepared with
      | Ok request -> request | Error _ -> fail "fixture serialization failed" in
    let outcome = if stream then
      Complete.complete_serialized ~sw ~net:env#net serialized ()
    else Complete.complete_stream_serialized ~sw ~net:env#net serialized
      ~on_event:(fun _ -> ()) () in
    (match outcome.result with
     | Error (Http_client.AcceptRejected _) -> ()
     | Error _ | Ok _ -> fail "wrong streaming shape must reject before dispatch");
    match outcome.request_provenance with
    | Completion_outcome.Serialized _ -> ()
    | Completion_outcome.Not_serialized | Completion_outcome.Cache_reused _
    | Completion_outcome.External_unobserved | Completion_outcome.Interrupted_unobserved ->
      fail "wrong mode rejection discarded the supplied serialization") [false; true]
;;

(* A consumer wraps the built-in HTTP transport to observe or rewrite the
   request before forwarding it. The wrapper that forwards the request as it
   came gets the admitted bytes on the wire and an observation of those
   bytes under its capture_id. The wrapper that changes only the capture_id
   still sends the admitted bytes, and the observation carries the wrapper's
   capture_id with the same digest. The wrapper that replaces the messages
   gets a body built from its own messages. *)
type admitted_body_wrapper =
  | Forwards_request
  | Rebinds_capture_id
  | Replaces_messages

let test_http_transport_sends_the_admitted_body () =
  Eio_main.run @@ fun env ->
  try Eio.Switch.run @@ fun sw ->
    List.iter (fun stream ->
      List.iter (fun wrapper ->
        let captured = ref None in
        let url =
          if stream then
            start_sse_server ~sw ~net:env#net ~capture_body:captured
              (anthropic_sse_response "ok")
          else start_mock_server ~sw ~net:env#net ~capture_body:captured
              (anthropic_response "ok") in
        let config = make_config url in
        let http = Complete.make_http_transport ~sw ~net:env#net () in
        let handed = ref None in
        let replacement = "replaced by the wrapper" in
        let admitted_capture_id = "capture-at-admission" in
        let wrapper_capture_id = "capture-set-by-the-wrapper" in
        let forwarded (request : Llm_transport.completion_request) =
          handed := request.admitted_http_body;
          match wrapper with
          | Forwards_request -> request
          | Rebinds_capture_id -> { request with capture_id = Some wrapper_capture_id }
          | Replaces_messages ->
            { request with messages = [ Types.user_msg replacement ] } in
        let transport =
          { Llm_transport.invoke_sync = (fun request -> http.invoke_sync (forwarded request))
          ; invoke_stream = (fun ?on_telemetry ~on_event request ->
              http.invoke_stream ?on_telemetry ~on_event (forwarded request)) } in
        let observed = ref None in
        let request_wire_observer observation = observed := Some observation; Ok () in
        let serialized =
          match Complete.admit_request_body ~stream
                  (Complete.prepare_request ~config ~messages
                     ~capture_id:admitted_capture_id ()) with
          | Ok serialized -> serialized
          | Error _ -> fail "fixture serialization failed" in
        let outcome =
          if stream then
            Complete.complete_stream_serialized ~sw ~net:env#net ~transport
              ~request_wire_observer serialized ~on_event:(fun _ -> ()) ()
          else
            Complete.complete_serialized ~sw ~net:env#net ~transport
              ~request_wire_observer serialized () in
        (match outcome.result with
         | Ok _ -> ()
         | Error _ -> fail "the wrapped HTTP transport did not complete");
        let admitted = match !handed with Some body -> body
          | None -> fail "the transport was handed no admitted body" in
        let sent = match !captured with Some body -> body
          | None -> fail "peer did not receive the generation body" in
        let observed = match !observed with Some observation -> observation
          | None -> fail "the serialization was not observed" in
        let admitted_request = admitted.serialized_request in
        let check_admitted_bytes_observed_under capture_id =
          check string "peer received the admitted bytes" admitted_request.body sent;
          check string "the observation carries the admitted digest"
            admitted_request.body_sha256 observed.Request_wire_observer.body_sha256;
          check int "the observation carries the admitted byte count"
            (String.length admitted_request.body) observed.body_bytes;
          check (option string) "the observation carries the sending request's capture_id"
            (Some capture_id) observed.capture_id in
        match wrapper with
        | Forwards_request -> check_admitted_bytes_observed_under admitted_capture_id
        | Rebinds_capture_id -> check_admitted_bytes_observed_under wrapper_capture_id
        | Replaces_messages ->
          check bool "the wrapper's messages are on the wire" true
            (Agent_core_strings.contains_substring ~needle:replacement ~haystack:sent);
          check bool "the earlier bytes are not sent for a replaced request" false
            (String.equal admitted_request.body sent);
          check bool "a replaced request is observed as its own serialization" false
            (String.equal admitted_request.body_sha256 observed.body_sha256))
        [ Forwards_request; Rebinds_capture_id; Replaces_messages ])
      [false; true];
    Eio.Switch.fail sw Exit
  with Exit -> ()
;;

let test_prepared_work_timeout_retains_serialization () =
  Eio_main.run @@ fun env ->
  try Eio.Switch.run @@ fun sw ->
    let clock = Eio_mock.Clock.make () in
    let captured = ref None in
    let url = start_mock_server ~sw ~net:env#net ~capture_body:captured
      ~on_request:(fun () ->
        Eio_mock.Clock.set_time clock 1.;
        Eio.Fiber.await_cancel ()) (anthropic_response "must time out") in
    let config = make_config url in
    let prepared = Complete.prepare_request ~config ~messages () in
    let serialized = match Complete.admit_request_body ~stream:false prepared with
      | Ok request -> request | Error _ -> fail "fixture serialization failed" in
    let outcome = Complete.complete_serialized ~sw ~net:env#net ~clock
      ~call_timeout_s:1. serialized () in
    (match outcome.result with
     | Error (Http_client.TimeoutError {phase=Http_client.Non_streaming_body;_}) -> ()
     | Error _ | Ok _ -> fail "peer-triggered clock must expire the provider round trip");
    (match outcome.request_provenance with
     | Completion_outcome.Serialized request ->
       let body = match !captured with Some body -> body
         | None -> fail "deadline moved before peer received the request" in
       check string "interruption preserves known peer body"
         Agent_core_sha256.(digest_string body |> to_hex) request.body_sha256
     | Completion_outcome.Not_serialized | Completion_outcome.Cache_reused _
     | Completion_outcome.External_unobserved | Completion_outcome.Interrupted_unobserved ->
       fail "work timeout discarded known prepared serialization");
    Eio.Switch.fail sw Exit
  with Exit -> ()
;;

let test_native_http_pricing ~stream ~via_transport ~reported () =
  let catalog scale =
    let source = Printf.sprintf {|
[[providers]]
id = "http-price"
kind = "openai_compat"
base_url = "https://pricing.invalid"
request_path = "/v1/chat/completions"
auth = "none"
capabilities_base = "openai_chat"
[[models]]
model_id = "priced-http-model"
provider_name = "http-price"
base = "openai_chat"
input_per_million = %.1f
output_per_million = %.1f
|} scale (2.0 *. scale) in
    match Model_catalog.of_toml_string ~source:"native HTTP pricing fixture" source with
    | Ok catalog -> catalog | Error detail -> fail detail in
  let previous = Llm_provider.Catalog_snapshot.current () in
  Fun.protect ~finally:(fun () -> Llm_provider.Catalog_snapshot.publish previous)
    (fun () ->
      (Llm_provider.Catalog_snapshot.publish (Agent_core_test_deps.admit_catalogs ~models:(Some ((catalog 1.0))) ~providers:(None)));
      let model = if reported then ["model", `String "priced-http-model"] else [] in
      let usage = `Assoc ["prompt_tokens", `Int 1_000_000; "completion_tokens", `Int 1_000_000] in
      let body = if stream then
          let chunk choices extra = Yojson.Safe.to_string (`Assoc
            (["id", `String "priced-http"; "object", `String "chat.completion.chunk";
              "choices", `List choices] @ model @ extra)) in
          "data: " ^ chunk [`Assoc ["index", `Int 0; "delta", `Assoc ["content", `String "ok"];
            "finish_reason", `Null]] [] ^ "\n\ndata: " ^
          chunk [`Assoc ["index", `Int 0; "delta", `Assoc []; "finish_reason", `String "stop"]]
            ["usage", usage] ^ "\n\ndata: [DONE]\n\n"
        else Yojson.Safe.to_string (`Assoc
          (["id", `String "priced-http"; "object", `String "chat.completion";
            "choices", `List [`Assoc ["index", `Int 0; "message", `Assoc
              ["role", `String "assistant"; "content", `String "ok"];
              "finish_reason", `String "stop"]]; "usage", usage] @ model)) in
      Eio_main.run (fun env -> try Eio.Switch.run (fun sw ->
        let on_request () = (Llm_provider.Catalog_snapshot.publish (Agent_core_test_deps.admit_catalogs ~models:(Some ((catalog 10.0))) ~providers:(None))) in
        let base_url = if stream then start_sse_server ~sw ~net:env#net ~on_request body
          else start_mock_server ~sw ~net:env#net ~on_request body in
        let config = Provider_config.make ~kind:OpenAI_compat ~provider_id:"http-price"
            ~model_id:"priced-http-model" ~base_url () in
        let transport = if via_transport then Some (Complete.make_http_transport ~sw ~net:env#net ())
          else None in
        let result = if stream then Complete.complete_stream ~sw ~net:env#net ?transport
            ~config ~messages:[Types.user_msg "answer"] ~on_event:(fun _ -> ()) ()
          else Complete.complete ~sw ~net:env#net ?transport ~config
            ~messages:[Types.user_msg "answer"] () in
        (match result.Completion_outcome.result with
         | Error _ -> fail "native pricing completion failed"
         | Ok response ->
           check (option (float 1e-9)) "native response uses captured rates only for a reported ID"
             (if reported then Some 3.0 else None)
             (Option.bind response.usage (fun usage -> usage.cost_usd));
           check bool "raw model observation survives lower display patches" true
             (Option.bind response.telemetry (fun telemetry -> telemetry.Types.reported_model)
              = Some (if reported then Types.Provider_reported_model "priced-http-model"
                else Types.Provider_model_not_reported)));
        Eio.Switch.fail sw Exit)
      with Exit -> ()))
;;

(* Gemini reports [usageMetadata.totalTokenCount] beside the counts the backend
   folds into [output_tokens]. That fold assumes the provider counts thoughts
   outside [candidatesTokenCount], which is a convention rather than a
   documented guarantee, so both paths carry a disagreement as a telemetry
   observation instead of failing the response or re-summing. These cases pin
   the three properties the fold relies on: stream and sync land the same
   verdict on the same field, the verdict never changes [usage], and a response
   that disagrees on several chunks keeps the first one. *)
let gemini_usage_response ?finish_reason ?(total = 400) () =
  let finish =
    match finish_reason with
    | Some reason -> Printf.sprintf {|,"finishReason":"%s"|} reason
    | None -> ""
  in
  Printf.sprintf
    {|{"candidates":[{"content":{"role":"model","parts":[{"text":"hi"}]}%s}],"usageMetadata":{"promptTokenCount":100,"candidatesTokenCount":40,"thoughtsTokenCount":260,"totalTokenCount":%d}}|}
    finish total
;;

let gemini_observation_config endpoint =
  Provider_config.make
    ~kind:Provider_config.Gemini
    ~model_id:"fixture-gemini"
    ~base_url:(endpoint ^ "/v1/projects/fixture/locations/global/publishers/google")
    ~auth_scheme:Provider_config.Bearer_token
    ~api_key:"fixture-key"
    ~model_capabilities_override:Capabilities.gemini_capabilities
    ()
;;

let test_gemini_total_token_mismatch_same_on_both_paths () =
  List.iter
    (fun stream ->
      List.iter
        (fun (total, expected) ->
          Eio_main.run (fun env ->
            try
              Eio.Switch.run (fun sw ->
                let body = gemini_usage_response ~finish_reason:"STOP" ~total () in
                let body = if stream then "data: " ^ body ^ "\n\n" else body in
                let endpoint = start_mock_server ~sw ~net:env#net body in
                let config = gemini_observation_config endpoint in
                let result =
                  if stream
                  then
                    (Complete.complete_stream ~sw ~net:env#net ~config ~messages
                       ~on_event:(fun _ -> ()) ()).Llm_provider.Completion_outcome.result
                  else
                    (Complete.complete ~sw ~net:env#net ~config ~messages ())
                      .Llm_provider.Completion_outcome.result
                in
                (match result with
                 | Error _ ->
                   fail
                     (Printf.sprintf "%s path failed on a usage observation"
                        (if stream then "stream" else "sync"))
                 | Ok response ->
                   (match response.Types.usage with
                    | Some usage ->
                      check int "input tokens are untouched" 100 usage.input_tokens;
                      check int "output tokens keep the thoughts fold" 300
                        usage.output_tokens
                    | None -> fail "expected usage");
                   (match response.Types.telemetry with
                    | Some telemetry ->
                      check bool "the same field carries the verdict" true
                        (telemetry.Types.total_token_mismatch = expected)
                    | None -> fail "expected telemetry");
                   check bool "a disagreement does not change the stop reason" true
                     (response.Types.stop_reason = Types.EndTurn));
                Eio.Switch.fail sw Exit)
            with Exit -> ()))
        [ 500, Some (400, 500); 400, None ])
    [ false; true ]
;;

let test_gemini_total_token_mismatch_keeps_the_first_verdict () =
  Eio_main.run (fun env ->
    try
      Eio.Switch.run (fun sw ->
        let first = gemini_usage_response ~total:500 () in
        let second = gemini_usage_response ~finish_reason:"STOP" ~total:400 () in
        let body = "data: " ^ first ^ "\n\ndata: " ^ second ^ "\n\n" in
        let endpoint = start_mock_server ~sw ~net:env#net body in
        let config = gemini_observation_config endpoint in
        let result =
          (Complete.complete_stream ~sw ~net:env#net ~config ~messages
             ~on_event:(fun _ -> ()) ()).Llm_provider.Completion_outcome.result
        in
        (match result with
         | Error _ -> fail "stream failed on a usage observation"
         | Ok response ->
           (match response.Types.telemetry with
            | Some telemetry ->
              check bool "one response records the first disagreement only" true
                (telemetry.Types.total_token_mismatch = Some (400, 500))
            | None -> fail "expected telemetry"));
        Eio.Switch.fail sw Exit)
    with Exit -> ())
;;

let test_gemini_explicit_cache_lifecycle_and_tool_use_prompt_tokens () =
  let large_system = String.make 5000 's' in
  let tools =
    [ `Assoc
        [ "name", `String "search_docs"
        ; "description", `String "Search project documentation"
        ; "input_schema", `Assoc [ "type", `String "object" ]
        ]
    ]
  in
  let start_gemini_cache_server
        ~sw
        ~net
        ~evict_mode
        ~create_count
        ~create_headers
        ~seen_bodies
        ~stream
    =
    let port = fresh_port () in
    let handler _conn req body =
      let request_body = Eio.Buf_read.(of_flow ~max_size:max_int body |> take_all) in
      let path = Cohttp.Request.uri req |> Uri.path in
      if String.ends_with ~suffix:"/cachedContents" path
      then (
        incr create_count;
        create_headers := Cohttp.Header.to_list (Cohttp.Request.headers req);
        let json = Yojson.Safe.from_string request_body in
        let open Yojson.Safe.Util in
        check string "cachedContents model prefix" "models/fixture-gemini"
          (json |> member "model" |> to_string);
        check string "cachedContents ttl" "300s" (json |> member "ttl" |> to_string);
        check bool "cachedContents carries systemInstruction" true
          (json |> member "systemInstruction" <> `Null);
        check bool "cachedContents carries tools" true
          (json |> member "tools" <> `Null);
        Cohttp_eio.Server.respond_string
          ~status:`OK
          ~body:{|{"name":"cachedContents/cache-001","expireTime":"2099-01-01T00:00:00Z"}|}
          ())
      else (
        seen_bodies := request_body :: !seen_bodies;
        let json = Yojson.Safe.from_string request_body in
        let has_cached = Yojson.Safe.Util.(member "cachedContent" json <> `Null) in
        match !evict_mode, has_cached with
        | `Evict_404, true ->
          Cohttp_eio.Server.respond_string
            ~status:`Not_found
            ~body:{|{"error":{"code":404,"message":"CachedContent not found"}}|}
            ()
        | `Evict_403, true ->
          Cohttp_eio.Server.respond_string
            ~status:`Forbidden
            ~body:{|{"error":{"code":403,"message":"CachedContent not found (or permission denied)"}}|}
            ()
        | (`None | `Evict_404 | `Evict_403), _ ->
          let resp_json =
            {|{"candidates":[{"content":{"role":"model","parts":[{"text":"cached-ok"}]},"finishReason":"STOP"}],"usageMetadata":{"promptTokenCount":100,"toolUsePromptTokenCount":14,"candidatesTokenCount":20,"thoughtsTokenCount":10,"cachedContentTokenCount":80,"totalTokenCount":144},"modelVersion":"fixture-gemini"}|}
          in
          let body = if stream then "data: " ^ resp_json ^ "\n\n" else resp_json in
          Cohttp_eio.Server.respond_string ~status:`OK ~body ())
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
  in
  List.iter
    (fun (stream, use_serialized) ->
       Gemini_context_cache.clear_for_tests ();
       Eio_main.run (fun env ->
         try
           Eio.Switch.run (fun sw ->
             let evict_mode = ref `None in
             let create_count = ref 0 in
             let create_headers = ref [] in
             let seen_bodies = ref [] in
             let endpoint =
               start_gemini_cache_server
                 ~sw
                 ~net:env#net
                 ~evict_mode
                 ~create_count
                 ~create_headers
                 ~seen_bodies
                 ~stream
             in
             let config =
               Provider_config.make
                 ~kind:Provider_config.Gemini
                 ~model_id:"fixture-gemini"
                 ~base_url:(endpoint ^ "/v1beta")
                 ~api_key:"fixture-key"
                 ~headers:[ "x-goog-user-project", "proj-42" ]
                 ~system_prompt:large_system
                 ~explicit_context_cache_ttl_s:300
                 ~model_capabilities_override:Capabilities.gemini_capabilities
                 ()
             in
             let run_call_observed ~trace_context =
               let wire_obs = ref [] in
               let statuses = ref [] in
               let request_wire_observer obs =
                 wire_obs := obs :: !wire_obs;
                 Ok ()
               in
               let metrics =
                 { Metrics.noop with
                   on_http_status = (fun ~provider:_ ~model_id:_ ~status ->
                     statuses := status :: !statuses)
                 }
               in
               let outcome =
                 if use_serialized
                 then (
                   let serialized =
                     match
                       Complete.admit_request_body
                         ~stream
                         (Complete.prepare_request ~config ~messages ~tools ~trace_context ())
                     with
                     | Ok s -> s
                     | Error _ -> fail "admit_request_body failed"
                   in
                   if stream
                   then
                     Complete.complete_stream_serialized
                       ~sw
                       ~net:env#net
                       ~metrics
                       ~request_wire_observer
                       serialized
                       ~on_event:(fun _ -> ())
                       ()
                   else
                     Complete.complete_serialized
                       ~sw
                       ~net:env#net
                       ~metrics
                       ~request_wire_observer
                       serialized
                       ())
                 else if stream
                 then
                   Complete.complete_stream
                     ~sw
                     ~net:env#net
                     ~metrics
                     ~request_wire_observer
                     ~config
                     ~messages
                     ~tools
                     ~trace_context
                     ~on_event:(fun _ -> ())
                     ()
                 else
                   Complete.complete
                     ~sw
                     ~net:env#net
                     ~metrics
                     ~request_wire_observer
                     ~config
                     ~messages
                     ~tools
                     ~trace_context
                     ()
               in
               outcome, List.rev !wire_obs, List.rev !statuses
             in
             let label = Printf.sprintf "stream=%b serialized=%b" stream use_serialized in
             let trace_turn_1 =
               [ "traceparent", "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01"
               ; "tracestate", "masc=turn1"
               ]
             in
             let trace_turn_2 =
               [ "traceparent", "00-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa-bbbbbbbbbbbbbbbb-01"
               ; "tracestate", "masc=turn2"
               ]
             in
             let trace_turn_3 =
               [ "traceparent", "00-cccccccccccccccccccccccccccccccc-dddddddddddddddd-01" ]
             in
             (* Turn 1: cold create + dispatch with cachedContent *)
             let outcome1, obs1, statuses1 = run_call_observed ~trace_context:trace_turn_1 in
             (match outcome1.Llm_provider.Completion_outcome.result with
              | Error _ -> fail (label ^ ": turn 1 failed")
              | Ok resp ->
                check int (label ^ ": create called once on cold turn") 1 !create_count;
                check bool (label ^ ": create POST includes custom header") true
                  (List.exists
                     (fun (k, v) ->
                        String.equal (String.lowercase_ascii k) "x-goog-user-project"
                        && String.equal v "proj-42")
                     !create_headers);
                check bool (label ^ ": create POST forwards traceparent header") true
                  (List.exists
                     (fun (k, v) ->
                        String.equal (String.lowercase_ascii k) "traceparent"
                        && String.equal v "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01")
                     !create_headers);
                check int (label ^ ": single content-type header on create POST") 1
                  (List.length
                     (List.filter
                        (fun (k, _) ->
                           String.equal (String.lowercase_ascii k) "content-type")
                        !create_headers));
                check int (label ^ ": turn 1 emits one wire observation") 1 (List.length obs1);
                check (list int) (label ^ ": turn 1 status") [ 200 ] statuses1;
                (match resp.Types.usage with
                 | Some u ->
                   check int (label ^ ": input_tokens folds toolUsePromptTokenCount") 114
                     u.input_tokens;
                   check int (label ^ ": cache_read_input_tokens") 80 u.cache_read_input_tokens;
                   check int (label ^ ": output_tokens folds thoughts") 30 u.output_tokens
                 | None -> fail (label ^ ": expected usage"));
                (match resp.Types.telemetry with
                 | Some t ->
                   check (option int) (label ^ ": telemetry.tool_use_prompt_tokens") (Some 14)
                     t.tool_use_prompt_tokens;
                   check bool (label ^ ": total_token_mismatch agrees") true
                     (t.total_token_mismatch = None)
                 | None -> fail (label ^ ": expected telemetry")));
             let body1 = Yojson.Safe.from_string (List.hd !seen_bodies) in
             check string (label ^ ": turn 1 sends cachedContent") "cachedContents/cache-001"
               Yojson.Safe.Util.(body1 |> member "cachedContent" |> to_string);
             check bool (label ^ ": turn 1 omits systemInstruction") true
               Yojson.Safe.Util.(body1 |> member "systemInstruction" = `Null);
             check bool (label ^ ": turn 1 omits tools") true
               Yojson.Safe.Util.(body1 |> member "tools" = `Null);
             (* Turn 2: warm reuse across distinct per-span trace_context without second POST /cachedContents *)
             let outcome2, obs2, statuses2 = run_call_observed ~trace_context:trace_turn_2 in
             (match outcome2.Llm_provider.Completion_outcome.result with
              | Error _ -> fail (label ^ ": turn 2 failed")
              | Ok _ ->
                check int (label ^ ": create still called only once on warm reuse") 1 !create_count;
                check int (label ^ ": turn 2 emits one wire observation") 1 (List.length obs2);
                check (list int) (label ^ ": turn 2 status") [ 200 ] statuses2);
             (* Turn 3: stale cachedContent (404 on sync, 403 on stream) -> invalidate + implicit retry
                with ONE wire observation matching final provenance and ZERO spurious 404/403 status *)
             evict_mode := if stream then `Evict_403 else `Evict_404;
             let outcome3, obs3, statuses3 = run_call_observed ~trace_context:trace_turn_3 in
             (match outcome3.Llm_provider.Completion_outcome.result with
              | Error _ -> fail (label ^ ": turn 3 fallback failed")
              | Ok _ -> ());
             check int (label ^ ": fallback emits exactly ONE wire observation") 1
               (List.length obs3);
             check (list int) (label ^ ": fallback suppresses spurious 404/403 status") [ 200 ]
               statuses3;
             let fallback_raw = List.hd !seen_bodies in
             (match outcome3.request_provenance, obs3 with
              | Completion_outcome.Serialized sealed, [ observed ] ->
                check string (label ^ ": fallback provenance matches implicit retry body")
                  Agent_core_sha256.(digest_string fallback_raw |> to_hex)
                  sealed.body_sha256;
                check bool (label ^ ": fallback wire observation matches final provenance") true
                  (String.equal observed.body_sha256 sealed.body_sha256)
              | _ -> fail (label ^ ": expected single serialized provenance and observation"));
             let fallback_body = Yojson.Safe.from_string fallback_raw in
             check bool (label ^ ": fallback omits cachedContent") true
               Yojson.Safe.Util.(fallback_body |> member "cachedContent" = `Null);
             check bool (label ^ ": fallback restores systemInstruction") true
               Yojson.Safe.Util.(fallback_body |> member "systemInstruction" <> `Null);
             check bool (label ^ ": fallback restores tools") true
               Yojson.Safe.Util.(fallback_body |> member "tools" <> `Null);
             (* Invalid non-positive explicit_context_cache_ttl_s fails closed *)
             let invalid_cfg =
               { config with explicit_context_cache_ttl_s = Some 0 }
             in
             (match Complete_common.request_admission invalid_cfg with
              | Error _ -> ()
              | Ok () -> fail "non-positive explicit_context_cache_ttl_s must fail closed");
             Eio.Switch.fail sw Exit)
         with Exit -> ()))
    [ false, false; true, false; false, true; true, true ];
  Gemini_context_cache.clear_for_tests ()
;;

let test_gemini_single_auth_resolve_and_bearer_rotation () =
  let large_system = String.make 5000 'a' in
  List.iter
    (fun stream ->
       Gemini_context_cache.clear_for_tests ();
       Eio_main.run (fun env ->
         try
           Eio.Switch.run (fun sw ->
             let evict_next = ref false in
             let create_count = ref 0 in
             let create_auths = ref [] in
             let gen_auths = ref [] in
             let port = fresh_port () in
             let handler _conn req body =
               let req_body = Eio.Buf_read.(of_flow ~max_size:max_int body |> take_all) in
               let path = Cohttp.Request.uri req |> Uri.path in
               let auth =
                 Cohttp.Header.get (Cohttp.Request.headers req) "authorization"
                 |> Option.value ~default:""
               in
               if String.ends_with ~suffix:"/cachedContents" path
               then (
                 incr create_count;
                 create_auths := auth :: !create_auths;
                 Cohttp_eio.Server.respond_string
                   ~status:`OK
                   ~body:{|{"name":"cachedContents/vertex-001","expireTime":"2099-01-01T00:00:00Z"}|}
                   ())
               else (
                 gen_auths := auth :: !gen_auths;
                 let json = Yojson.Safe.from_string req_body in
                 let has_cached = Yojson.Safe.Util.(member "cachedContent" json <> `Null) in
                 if !evict_next && has_cached
                 then
                   Cohttp_eio.Server.respond_string
                     ~status:`Not_found
                     ~body:{|{"error":{"code":404,"message":"CachedContent not found"}}|}
                     ()
                 else (
                   let resp_json =
                     {|{"candidates":[{"content":{"role":"model","parts":[{"text":"vertex-ok"}]},"finishReason":"STOP"}],"usageMetadata":{"promptTokenCount":50,"candidatesTokenCount":5,"totalTokenCount":55},"modelVersion":"fixture-gemini"}|}
                   in
                   let body = if stream then "data: " ^ resp_json ^ "\n\n" else resp_json in
                   Cohttp_eio.Server.respond_string ~status:`OK ~body ()))
             in
             let socket =
               Eio.Net.listen
                 env#net
                 ~sw
                 ~backlog:8
                 ~reuse_addr:true
                 (`Tcp (Eio.Net.Ipaddr.V4.loopback, port))
             in
             let server = Cohttp_eio.Server.make ~callback:handler () in
             Eio.Fiber.fork ~sw (fun () ->
               Cohttp_eio.Server.run socket server ~on_error:(fun _ -> ()));
             let resolve_calls = ref 0 in
             let current_token = ref "fixture-oauth-hour-1" in
             let credential_source =
               Provider_config.Refreshable_credential
                 (fun () ->
                    incr resolve_calls;
                    Ok (Secret.of_string !current_token))
             in
             let config =
               Provider_config.make
                 ~kind:Provider_config.Gemini
                 ~model_id:"fixture-gemini"
                 ~base_url:(Printf.sprintf "http://127.0.0.1:%d/v1beta" port)
                 ~auth_scheme:Provider_config.Bearer_token
                 ~credential_source
                 ~system_prompt:large_system
                 ~explicit_context_cache_ttl_s:300
                 ~model_capabilities_override:Capabilities.gemini_capabilities
                 ()
             in
             let run_turn () =
               if stream
               then
                 (Complete.complete_stream
                    ~sw
                    ~net:env#net
                    ~config
                    ~messages
                    ~on_event:(fun _ -> ())
                    ())
                   .Llm_provider.Completion_outcome.result
               else
                 (Complete.complete ~sw ~net:env#net ~config ~messages ())
                   .Llm_provider.Completion_outcome.result
             in
             let label = Printf.sprintf "stream=%b" stream in
             (* Turn 1: cold create + generateContent must resolve auth headers ONCE *)
             (match run_turn () with
              | Ok _ -> ()
              | Error _ -> fail (label ^ ": turn 1 failed"));
             check int (label ^ ": turn 1 resolves auth_headers exactly once") 1 !resolve_calls;
             check int (label ^ ": turn 1 creates cachedContents once") 1 !create_count;
             check (list string) (label ^ ": create saw hour-1 bearer")
               [ "Bearer fixture-oauth-hour-1" ] !create_auths;
             check (list string) (label ^ ": generate saw identical hour-1 bearer")
               [ "Bearer fixture-oauth-hour-1" ] !gen_auths;
             (* Turn 2: rotate OAuth token -> MUST reuse cachedContents without creating a second one *)
             current_token := "fixture-oauth-hour-2";
             (match run_turn () with
              | Ok _ -> ()
              | Error _ -> fail (label ^ ": turn 2 failed"));
             check int (label ^ ": turn 2 resolves auth_headers once (total 2)") 2 !resolve_calls;
             check int (label ^ ": rotating bearer token reuses cachedContents (still 1 create)")
               1 !create_count;
             check string (label ^ ": turn 2 generate used rotated hour-2 bearer")
               "Bearer fixture-oauth-hour-2" (List.hd !gen_auths);
             (* Turn 3: stale 404 fallback must ALSO reuse the single resolved auth_headers *)
             evict_next := true;
             current_token := "fixture-oauth-hour-3";
             (match run_turn () with
              | Ok _ -> ()
              | Error _ -> fail (label ^ ": turn 3 fallback failed"));
             check int (label ^ ": turn 3 fallback resolves auth_headers once (total 3)")
               3 !resolve_calls;
             Eio.Switch.fail sw Exit)
         with Exit -> ()))
    [ false; true ];
  Gemini_context_cache.clear_for_tests ()
;;

let test_gemini_401_invalidates_and_recovers_once () =
  let large_system = String.make 5000 'z' in
  List.iter
    (fun stream ->
       Gemini_context_cache.clear_for_tests ();
       Eio_main.run (fun env ->
         try
           Eio.Switch.run (fun sw ->
             let cached_token = ref (Some "fixture-revoked-token") in
             let invalidations = ref 0 in
             let refreshes = ref 0 in
             let create_calls = ref 0 in
             let gen_calls = ref 0 in
             let received_posts = ref 0 in
             let port = fresh_port () in
             let handler _conn req _body =
               if Cohttp.Request.meth req = `POST then incr received_posts;
               let path = Cohttp.Request.uri req |> Uri.path in
               let auth =
                 Cohttp.Header.get (Cohttp.Request.headers req) "authorization"
                 |> Option.value ~default:""
               in
               if String.ends_with ~suffix:"/cachedContents" path
               then (
                 incr create_calls;
                 if String.equal auth "Bearer fixture-fresh-token"
                 then
                   Cohttp_eio.Server.respond_string
                     ~status:`OK
                     ~body:{|{"name":"cachedContents/recovered-1","expireTime":"2099-01-01T00:00:00Z"}|}
                     ()
                 else
                   Cohttp_eio.Server.respond_string
                     ~status:`Unauthorized
                     ~body:{|{"error":{"code":401,"message":"token expired"}}|}
                     ())
               else (
                 incr gen_calls;
                 if String.equal auth "Bearer fixture-fresh-token"
                 then (
                   let resp_json =
                     {|{"candidates":[{"content":{"role":"model","parts":[{"text":"recovered-ok"}]},"finishReason":"STOP"}],"usageMetadata":{"promptTokenCount":10,"candidatesTokenCount":2,"totalTokenCount":12},"modelVersion":"fixture-gemini"}|}
                   in
                   let body = if stream then "data: " ^ resp_json ^ "\n\n" else resp_json in
                   Cohttp_eio.Server.respond_string ~status:`OK ~body ())
                 else
                   Cohttp_eio.Server.respond_string
                     ~status:`Unauthorized
                     ~body:{|{"error":{"code":401,"message":"token expired"}}|}
                     ())
             in
             let socket =
               Eio.Net.listen
                 env#net
                 ~sw
                 ~backlog:8
                 ~reuse_addr:true
                 (`Tcp (Eio.Net.Ipaddr.V4.loopback, port))
             in
             let server = Cohttp_eio.Server.make ~callback:handler () in
             Eio.Fiber.fork ~sw (fun () ->
               Cohttp_eio.Server.run socket server ~on_error:(fun _ -> ()));
             let credential_source =
               Provider_config.make_refreshable_credential
                 ~invalidate:(fun () ->
                   incr invalidations;
                   cached_token := None)
                 (fun () ->
                    match !cached_token with
                    | Some tok -> Ok (Secret.of_string tok)
                    | None ->
                      incr refreshes;
                      cached_token := Some "fixture-fresh-token";
                      Ok (Secret.of_string "fixture-fresh-token"))
             in
             let config =
               Provider_config.make
                 ~kind:Provider_config.Gemini
                 ~model_id:"fixture-gemini"
                 ~base_url:(Printf.sprintf "http://127.0.0.1:%d/v1beta" port)
                 ~auth_scheme:Provider_config.Bearer_token
                 ~credential_source
                 ~system_prompt:large_system
                 ~explicit_context_cache_ttl_s:300
                 ~model_capabilities_override:Capabilities.gemini_capabilities
                 ()
             in
             let run_turn () =
               let statuses = ref [] in
               let metrics =
                 { Metrics.noop with
                   on_http_status = (fun ~provider:_ ~model_id:_ ~status ->
                     statuses := status :: !statuses)
                 }
               in
               let counts = Http_request_observer.Dispatch_counts.create () in
               let before = !received_posts in
               let res = Http_request_observer.with_dispatch_counter counts (fun () ->
                 if stream
                 then
                   (Complete.complete_stream
                      ~sw
                      ~net:env#net
                      ~metrics
                      ~config
                      ~messages
                      ~on_event:(fun _ -> ())
                      ())
                     .Llm_provider.Completion_outcome.result
                 else
                   (Complete.complete ~sw ~net:env#net ~metrics ~config ~messages ())
                     .Llm_provider.Completion_outcome.result
               ) in
               let snapshot = Http_request_observer.Dispatch_counts.snapshot counts in
               let received = !received_posts - before in
               check int "native POST entries match the HTTP receiver" received snapshot.dispatched;
               check int "every actual HTTP response supplied headers" received snapshot.response_headers_received;
               res, List.rev !statuses
             in
             let label = Printf.sprintf "stream=%b" stream in
             (* Turn 1: stale token hits 401 on /cachedContents -> invalidates ONCE,
                refreshes immediately, and dispatches generateContent ONCE with the
                fresh token (zero doomed 401 generation RTT and zero double invalidation). *)
             let res1, statuses1 = run_turn () in
             (match res1 with
              | Ok _ -> ()
              | Error _ -> fail (label ^ ": turn 1 should recover from 401"));
             check int (label ^ ": invalidator called exactly once on 401") 1 !invalidations;
             check int (label ^ ": exactly one fresh token fetch") 1 !refreshes;
             check int (label ^ ": generateContent skipped doomed stale-token RTT") 1 !gen_calls;
             check (list int) (label ^ ": suppresses premature 401 status") [ 200 ] statuses1;
             (* Turn 2: 401 on /cachedContents was NOT negative-cached, so now creates cache! *)
             let res2, _ = run_turn () in
             (match res2 with
              | Ok _ -> ()
              | Error _ -> fail (label ^ ": turn 2 failed"));
             check int (label ^ ": 401 was not negative-cached (2nd create succeeded)")
               2 !create_calls;
             Eio.Switch.fail sw Exit)
         with Exit -> ()))
    [ false; true ];
  Gemini_context_cache.clear_for_tests ()
;;

let test_stream_non_cached_401_budget_and_knob_labels () =
  let large_system = String.make 5000 'q' in
  (* 1. Non-cached streaming 401 retry deducts first-attempt elapsed time from first_event_timeout_s *)
  Eio_main.run (fun env ->
    try
      Eio.Time.with_timeout_exn env#clock 5.0 @@ fun () ->
      Eio.Switch.run (fun sw ->
        let clock = Eio_mock.Clock.make () in
        let first_event_timeout_s = 0.35 in
        let cached_token = ref (Some "fixture-stale-noncached") in
        let invalidations = ref 0 in
        let gen_calls = ref 0 in
        let port = fresh_port () in
        let handler _conn req _body =
          incr gen_calls;
          let auth =
            Cohttp.Header.get (Cohttp.Request.headers req) "authorization"
            |> Option.value ~default:""
          in
          if String.equal auth "Bearer fixture-stale-noncached"
          then (
            Eio_mock.Clock.set_time clock 0.20;
            Cohttp_eio.Server.respond_string
              ~status:`Unauthorized
              ~body:{|{"error":{"code":401,"message":"expired"}}|}
              ())
          else (
            (* The retry reached the server, so the first request has
               already spent part of the turn budget. Fire the actual
               deadline the client armed, keeping these headers pending. *)
            Eio_mock.Clock.advance clock;
            Eio.Fiber.await_cancel ())
        in
        let socket =
          Eio.Net.listen env#net ~sw ~backlog:8 ~reuse_addr:true
            (`Tcp (Eio.Net.Ipaddr.V4.loopback, port))
        in
        let server = Cohttp_eio.Server.make ~callback:handler () in
        Eio.Fiber.fork ~sw (fun () ->
          Cohttp_eio.Server.run socket server ~on_error:(fun _ -> ()));
        let credential_source =
          Provider_config.make_refreshable_credential
            ~invalidate:(fun () ->
              incr invalidations;
              cached_token := None)
            (fun () ->
               match !cached_token with
               | Some tok -> Ok (Secret.of_string tok)
               | None ->
                 cached_token := Some "fixture-fresh-noncached";
                 Ok (Secret.of_string "fixture-fresh-noncached"))
        in
        let config =
          Provider_config.make
            ~kind:Provider_config.Gemini
            ~model_id:"fixture-gemini-no-cache"
            ~base_url:(Printf.sprintf "http://127.0.0.1:%d/v1beta" port)
            ~auth_scheme:Provider_config.Bearer_token
            ~credential_source
            ~model_capabilities_override:
              { Capabilities.gemini_capabilities with
                prompt_cache_wire = Capabilities.No_prompt_cache_wire
              }
            ()
        in
        let counts = Http_request_observer.Dispatch_counts.create () in
        let res = Http_request_observer.with_dispatch_counter counts (fun () ->
          (Complete.complete_stream
             ~sw
             ~net:env#net
             ~clock
             ~first_event_timeout_s
             ~config
             ~messages
             ~on_event:(fun _ -> ())
             ())
            .Llm_provider.Completion_outcome.result)
        in
        let observed = Http_request_observer.Dispatch_counts.snapshot counts in
        check int "both physical dispatches entered" !gen_calls observed.dispatched;
        check int "only the 401 headers arrived within the window" 1 observed.response_headers_received;
        (match res with
         | Error (Http_client.TimeoutError { phase = Http_client.First_token; _ }) -> ()
         | _ -> fail "non-cached stream 401 retry must deduct elapsed time and time out");
        check (float 1e-9) "the retry kept the turn's first-event deadline"
          first_event_timeout_s (Eio.Time.now clock);
        check int "non-cached 401 invalidated once" 1 !invalidations;
        check int "non-cached 401 retried once before hitting deducted budget" 2 !gen_calls;
        Eio.Switch.fail sw Exit)
    with Exit -> ());
  (* 2. body_timeout_s-only exhaustion reports body_timeout_s_exceeded in Streaming_summary,
        and non-positive streaming timeouts fail closed with AcceptRejected before /cachedContents *)
  Gemini_context_cache.clear_for_tests ();
  Eio_main.run (fun env ->
    try
      Eio.Switch.run (fun sw ->
        let create_calls = ref 0 in
        let port = fresh_port () in
        let handler _conn req _body =
          let path = Cohttp.Request.uri req |> Uri.path in
          if String.ends_with ~suffix:"/cachedContents" path
          then (
            incr create_calls;
            Eio.Time.sleep env#clock 0.25;
            Cohttp_eio.Server.respond_string
              ~status:`OK
              ~body:{|{"name":"cachedContents/slow-body","expireTime":"2099-01-01T00:00:00Z"}|}
              ())
          else
            Cohttp_eio.Server.respond_string
              ~status:`OK
              ~body:
                ("data: "
                 ^ {|{"candidates":[{"content":{"role":"model","parts":[{"text":"ok"}]},"finishReason":"STOP"}]}|}
                 ^ "\n\n")
              ()
        in
        let socket =
          Eio.Net.listen env#net ~sw ~backlog:8 ~reuse_addr:true
            (`Tcp (Eio.Net.Ipaddr.V4.loopback, port))
        in
        let server = Cohttp_eio.Server.make ~callback:handler () in
        Eio.Fiber.fork ~sw (fun () ->
          Cohttp_eio.Server.run socket server ~on_error:(fun _ -> ()));
        let config =
          Provider_config.make
            ~kind:Provider_config.Gemini
            ~model_id:"fixture-gemini"
            ~base_url:(Printf.sprintf "http://127.0.0.1:%d/v1beta" port)
            ~api_key:"fixture-key"
            ~system_prompt:large_system
            ~explicit_context_cache_ttl_s:300
            ~model_capabilities_override:Capabilities.gemini_capabilities
            ()
        in
        (* 2c: invalid non-positive first_event_timeout_s & body_timeout_s reject before /cachedContents *)
        (match
           (Complete.complete_stream
              ~sw
              ~net:env#net
              ~clock:env#clock
              ~first_event_timeout_s:0.0
              ~config
              ~messages
              ~on_event:(fun _ -> ())
              ())
             .Llm_provider.Completion_outcome.result
         with
         | Error (Http_client.AcceptRejected _) -> ()
         | _ -> fail "non-positive first_event_timeout_s must fail with AcceptRejected");
        (match
           (Complete.complete_stream
              ~sw
              ~net:env#net
              ~clock:env#clock
              ~body_timeout_s:(-1.0)
              ~config
              ~messages
              ~on_event:(fun _ -> ())
              ())
             .Llm_provider.Completion_outcome.result
         with
         | Error (Http_client.AcceptRejected _) -> ()
         | _ -> fail "negative body_timeout_s must fail with AcceptRejected");
        check int "invalid streaming deadlines never call POST /cachedContents" 0 !create_calls;
        (* 2b: body_timeout_s-only exhaustion carries body_timeout_s_exceeded terminal label *)
        let summaries = ref [] in
        let on_telemetry = function
          | Telemetry_event.Streaming_summary { terminal; _ } ->
            summaries := terminal :: !summaries
          | _ -> ()
        in
        (match
           (Complete.complete_stream
              ~sw
              ~net:env#net
              ~clock:env#clock
              ~body_timeout_s:0.08
              ~on_telemetry
              ~config
              ~messages
              ~on_event:(fun _ -> ())
              ())
             .Llm_provider.Completion_outcome.result
         with
         | Error (Http_client.TimeoutError { phase = Http_client.First_token; message }) ->
           check bool "message names body_timeout_s" true
             (String.starts_with ~prefix:"body_timeout_s" message)
         | _ -> fail "body_timeout_s-only exhaustion must return First_token TimeoutError");
        (match !summaries with
         | [ Telemetry_event.Terminal_error label ] ->
           check string "summary terminal names body_timeout_s_exceeded"
             "body_timeout_s_exceeded:awaiting_first_event" label
         | _ -> fail "expected single Streaming_summary with body_timeout_s_exceeded");
        Eio.Switch.fail sw Exit)
    with Exit -> ());
  Gemini_context_cache.clear_for_tests ()
;;

let test_gemini_context_cache_single_flight_and_cancellation () =
  Gemini_context_cache.clear_for_tests ();
  let large_system = String.make 5000 'c' in
  let prefix =
    Backend_gemini.extract_cacheable_prefix
      ~config:
        (Provider_config.make
           ~kind:Provider_config.Gemini
           ~model_id:"fixture-gemini"
           ~base_url:"http://127.0.0.1/v1beta"
           ~system_prompt:large_system
           ())
      ~messages
      ()
  in
  (* 1. N=6 concurrent Eio fibers coalesce into ONE outbound POST /cachedContents *)
  Eio_main.run (fun env ->
    try
      Eio.Switch.run (fun sw ->
        let create_calls = Atomic.make 0 in
        let leader_entered, mark_leader_entered = Eio.Promise.create () in
        let gate, open_gate = Eio.Promise.create () in
        let port = fresh_port () in
        let handler _conn _req _body =
          let n = Atomic.fetch_and_add create_calls 1 + 1 in
          if n = 1
          then (
            Eio.Promise.resolve mark_leader_entered ();
            Eio.Promise.await gate);
          Cohttp_eio.Server.respond_string
            ~status:`OK
            ~body:
              (Printf.sprintf
                 {|{"name":"cachedContents/coalesced-%d","expireTime":"2099-01-01T00:00:00Z"}|}
                 n)
            ()
        in
        let socket =
          Eio.Net.listen
            env#net
            ~sw
            ~backlog:16
            ~reuse_addr:true
            (`Tcp (Eio.Net.Ipaddr.V4.loopback, port))
        in
        let server = Cohttp_eio.Server.make ~callback:handler () in
        Eio.Fiber.fork ~sw (fun () ->
          Cohttp_eio.Server.run socket server ~on_error:(fun _ -> ()));
        let config =
          Provider_config.make
            ~kind:Provider_config.Gemini
            ~model_id:"fixture-gemini"
            ~base_url:(Printf.sprintf "http://127.0.0.1:%d/v1beta" port)
            ~api_key:"fixture-key"
            ~system_prompt:large_system
            ~explicit_context_cache_ttl_s:300
            ~model_capabilities_override:Capabilities.gemini_capabilities
            ()
        in
        let results = Array.make 6 None in
        Eio.Switch.run (fun work_sw ->
          for i = 0 to 5 do
            Eio.Fiber.fork ~sw:work_sw (fun () ->
              results.(i)
              <- Gemini_context_cache.resolve_or_create
                   ~net:env#net
                   ~clock:env#clock
                   ~config
                   ~auth_headers:[ "x-goog-api-key", "fixture-key" ]
                   ~ttl_s:300
                   ~prefix
                   ())
          done;
          Eio.Promise.await leader_entered;
          Eio.Fiber.yield ();
          Eio.Fiber.yield ();
          Eio.Promise.resolve open_gate ());
        check int "6 concurrent fibers trigger exactly 1 POST /cachedContents"
          1 (Atomic.get create_calls);
        Array.iter
          (fun res ->
             match res with
             | Some (h : Gemini_context_cache.handle) ->
               check string "all fibers receive shared resource_name"
                 "cachedContents/coalesced-1" h.resource_name
             | None -> fail "expected Some coalesced handle")
          results;
        Eio.Switch.fail sw Exit)
    with Exit -> ());
  (* 2. Leader cancellation cleans up in-flight slot so waiter wakes with None (never hangs)
        and subsequent caller creates cleanly *)
  Gemini_context_cache.clear_for_tests ();
  Eio_main.run (fun env ->
    try
      Eio.Switch.run (fun sw ->
        let create_calls = Atomic.make 0 in
        let leader_entered, mark_leader_entered = Eio.Promise.create () in
        let never_gate, _ = Eio.Promise.create () in
        let port = fresh_port () in
        let handler _conn _req _body =
          let n = Atomic.fetch_and_add create_calls 1 + 1 in
          if n = 1
          then (
            Eio.Promise.resolve mark_leader_entered ();
            Eio.Promise.await never_gate);
          Cohttp_eio.Server.respond_string
            ~status:`OK
            ~body:{|{"name":"cachedContents/after-cancel","expireTime":"2099-01-01T00:00:00Z"}|}
            ()
        in
        let socket =
          Eio.Net.listen
            env#net
            ~sw
            ~backlog:16
            ~reuse_addr:true
            (`Tcp (Eio.Net.Ipaddr.V4.loopback, port))
        in
        let server = Cohttp_eio.Server.make ~callback:handler () in
        Eio.Fiber.fork ~sw (fun () ->
          Cohttp_eio.Server.run socket server ~on_error:(fun _ -> ()));
        let config =
          Provider_config.make
            ~kind:Provider_config.Gemini
            ~model_id:"fixture-gemini"
            ~base_url:(Printf.sprintf "http://127.0.0.1:%d/v1beta" port)
            ~api_key:"fixture-key"
            ~system_prompt:large_system
            ~explicit_context_cache_ttl_s:300
            ~model_capabilities_override:Capabilities.gemini_capabilities
            ()
        in
        let waiter_done, resolve_waiter_done = Eio.Promise.create () in
        let leader_cancelled = ref false in
        Eio.Switch.run (fun outer_sw ->
          let cancel_leader_promise, cancel_leader = Eio.Promise.create () in
          Eio.Fiber.fork ~sw:outer_sw (fun () ->
            try
              Eio.Switch.run (fun leader_sw ->
                Eio.Fiber.fork ~sw:leader_sw (fun () ->
                  Eio.Promise.await cancel_leader_promise;
                  Eio.Switch.fail leader_sw Exit);
                ignore
                  (Gemini_context_cache.resolve_or_create
                     ~net:env#net
                     ~clock:env#clock
                     ~config
                     ~auth_headers:[ "x-goog-api-key", "fixture-key" ]
                     ~ttl_s:300
                     ~prefix
                     ()
                   : Gemini_context_cache.handle option))
            with Exit -> leader_cancelled := true);
          Eio.Promise.await leader_entered;
          Eio.Fiber.fork ~sw:outer_sw (fun () ->
            let r =
              Gemini_context_cache.resolve_or_create
                ~net:env#net
                ~clock:env#clock
                ~config
                ~auth_headers:[ "x-goog-api-key", "fixture-key" ]
                ~ttl_s:300
                ~prefix
                ()
            in
            Eio.Promise.resolve resolve_waiter_done r);
          Eio.Fiber.yield ();
          Eio.Fiber.yield ();
          Eio.Promise.resolve cancel_leader ();
          let waiter_res =
            match
              Eio.Time.with_timeout env#clock 2.0 (fun () ->
                Ok (Eio.Promise.await waiter_done))
            with
            | Ok r -> r
            | Error `Timeout -> fail "waiter hung after leader cancellation!"
          in
          check bool "waiter woke with None after leader cancellation" true
            (Option.is_none waiter_res));
        check bool "leader switch cancelled" true !leader_cancelled;
        (* Subsequent call succeeds cleanly because in-flight slot was evicted *)
        (match
           Gemini_context_cache.resolve_or_create
             ~net:env#net
             ~clock:env#clock
             ~config
             ~auth_headers:[ "x-goog-api-key", "fixture-key" ]
             ~ttl_s:300
             ~prefix
             ()
         with
         | Some h ->
           check string "post-cancel call creates cache cleanly"
             "cachedContents/after-cancel" h.resource_name
         | None -> fail "expected post-cancel resolve_or_create to succeed");
        Eio.Switch.fail sw Exit)
    with Exit -> ());
  Gemini_context_cache.clear_for_tests ()
;;

let test_gemini_context_cache_negative_4xx_and_transient_retry () =
  Gemini_context_cache.clear_for_tests ();
  let large_system = String.make 5000 'n' in
  Eio_main.run (fun env ->
    try
      Eio.Switch.run (fun sw ->
        let status_to_return = ref `Bad_request in
        let create_calls = ref 0 in
        let port = fresh_port () in
        let handler _conn _req _body =
          incr create_calls;
          match !status_to_return with
          | `OK ->
            Cohttp_eio.Server.respond_string
              ~status:`OK
              ~body:{|{"name":"cachedContents/live-1","expireTime":"2099-01-01T00:00:00Z"}|}
              ()
          | (`Bad_request | `Internal_server_error | `Too_many_requests | `Forbidden | `Unauthorized) as st ->
            Cohttp_eio.Server.respond_string
              ~status:st
              ~body:{|{"error":{"message":"simulated error"}}|}
              ()
        in
        let socket =
          Eio.Net.listen
            env#net
            ~sw
            ~backlog:8
            ~reuse_addr:true
            (`Tcp (Eio.Net.Ipaddr.V4.loopback, port))
        in
        let server = Cohttp_eio.Server.make ~callback:handler () in
        Eio.Fiber.fork ~sw (fun () ->
          Cohttp_eio.Server.run socket server ~on_error:(fun _ -> ()));
        let mk_config tag =
          Provider_config.make
            ~kind:Provider_config.Gemini
            ~model_id:("fixture-gemini-" ^ tag)
            ~base_url:(Printf.sprintf "http://127.0.0.1:%d/v1beta" port)
            ~api_key:"fixture-key"
            ~system_prompt:large_system
            ~explicit_context_cache_ttl_s:300
            ~model_capabilities_override:Capabilities.gemini_capabilities
            ()
        in
        let resolve ?negative_ttl_s config =
          let prefix = Backend_gemini.extract_cacheable_prefix ~config ~messages () in
          Gemini_context_cache.resolve_or_create
            ~net:env#net
            ~clock:env#clock
            ?negative_ttl_s
            ~config
            ~auth_headers:[ "x-goog-api-key", "fixture-key" ]
            ~ttl_s:300
            ~prefix
            ()
        in
        (* 1. Permanent 400 INVALID_ARGUMENT is negative-cached *)
        status_to_return := `Bad_request;
        let cfg_400 = mk_config "400" in
        check bool "first 400 returns None" true (Option.is_none (resolve cfg_400));
        check int "first 400 sent 1 POST" 1 !create_calls;
        check bool "second call skips POST via negative cache" true
          (Option.is_none (resolve cfg_400));
        check int "still 1 POST on negative cache hit" 1 !create_calls;
        (* Negative TTL expiry allows retry *)
        let cfg_400_short = mk_config "400-short" in
        create_calls := 0;
        check bool "short-neg first 400 returns None" true
          (Option.is_none (resolve ~negative_ttl_s:0.03 cfg_400_short));
        check int "short-neg sent 1 POST" 1 !create_calls;
        Eio.Time.sleep env#clock 0.05;
        status_to_return := `OK;
        (match resolve ~negative_ttl_s:0.03 cfg_400_short with
         | Some h -> check string "recovered after negative TTL expiry" "cachedContents/live-1" h.resource_name
         | None -> fail "expected retry after negative TTL expiry");
        check int "retried after negative TTL expiry" 2 !create_calls;
        (* 2. 500, 429, 403, 401 are NEVER negative-cached *)
        List.iter
          (fun (tag, status) ->
             create_calls := 0;
             status_to_return := status;
             let cfg = mk_config tag in
             check bool (tag ^ ": first returns None") true (Option.is_none (resolve cfg));
             check bool (tag ^ ": second returns None") true (Option.is_none (resolve cfg));
             check int (tag ^ ": NOT negative-cached (2 POSTs)") 2 !create_calls)
          [ "500", `Internal_server_error
          ; "429", `Too_many_requests
          ; "403", `Forbidden
          ; "401", `Unauthorized
          ];
        Eio.Switch.fail sw Exit)
    with Exit -> ());
  Gemini_context_cache.clear_for_tests ()
;;

let test_gemini_explicit_cache_timeout_budget_deduction () =
  let large_system = String.make 5000 't' in
  (* Case A: Sync body_timeout_s exhausted during /cachedContents -> TimeoutError, 0 generateContent calls *)
  Gemini_context_cache.clear_for_tests ();
  Eio_main.run (fun env ->
    try
      Eio.Switch.run (fun sw ->
        let gen_calls = ref 0 in
        let port = fresh_port () in
        let handler _conn req _body =
          let path = Cohttp.Request.uri req |> Uri.path in
          if String.ends_with ~suffix:"/cachedContents" path
          then (
            Eio.Time.sleep env#clock 0.18;
            Cohttp_eio.Server.respond_string
              ~status:`OK
              ~body:{|{"name":"cachedContents/slow-1","expireTime":"2099-01-01T00:00:00Z"}|}
              ())
          else (
            incr gen_calls;
            Cohttp_eio.Server.respond_string
              ~status:`OK
              ~body:{|{"candidates":[{"content":{"role":"model","parts":[{"text":"late"}]},"finishReason":"STOP"}]}|}
              ())
        in
        let socket =
          Eio.Net.listen env#net ~sw ~backlog:8 ~reuse_addr:true
            (`Tcp (Eio.Net.Ipaddr.V4.loopback, port))
        in
        let server = Cohttp_eio.Server.make ~callback:handler () in
        Eio.Fiber.fork ~sw (fun () ->
          Cohttp_eio.Server.run socket server ~on_error:(fun _ -> ()));
        let config =
          Provider_config.make
            ~kind:Provider_config.Gemini
            ~model_id:"fixture-gemini"
            ~base_url:(Printf.sprintf "http://127.0.0.1:%d/v1beta" port)
            ~api_key:"fixture-key"
            ~system_prompt:large_system
            ~explicit_context_cache_ttl_s:300
            ~model_capabilities_override:Capabilities.gemini_capabilities
            ()
        in
        let res =
          (Complete.complete
             ~sw
             ~net:env#net
             ~clock:env#clock
             ~body_timeout_s:0.06
             ~config
             ~messages
             ())
            .Llm_provider.Completion_outcome.result
        in
        (match res with
         | Error (Http_client.TimeoutError { phase = Http_client.Non_streaming_body; _ }) -> ()
         | _ -> fail "sync: expected Non_streaming_body TimeoutError when cache exhausts budget");
        check int "sync: generateContent skipped when body budget exhausted" 0 !gen_calls;
        (* Stream: first_event_timeout_s exhausted during /cachedContents -> First_token TimeoutError, 0 generateContent *)
        Gemini_context_cache.clear_for_tests ();
        let sres =
          (Complete.complete_stream
             ~sw
             ~net:env#net
             ~clock:env#clock
             ~first_event_timeout_s:0.06
             ~config
             ~messages
             ~on_event:(fun _ -> ())
             ())
            .Llm_provider.Completion_outcome.result
        in
        (match sres with
         | Error (Http_client.TimeoutError { phase = Http_client.First_token; _ }) -> ()
         | _ -> fail "stream: expected First_token TimeoutError when cache exhausts budget");
        check int "stream: streamGenerateContent skipped when first_event budget exhausted"
          0 !gen_calls;
        Eio.Switch.fail sw Exit)
    with Exit -> ());
  (* Case B: Partial budget spent by /cachedContents (0.09s) leaves only 0.06s of 0.15s budget,
     so a 0.12s generateContent / streamGenerateContent MUST time out instead of getting a fresh 0.15s! *)
  List.iter
    (fun stream ->
       Gemini_context_cache.clear_for_tests ();
       Eio_main.run (fun env ->
         try
           Eio.Switch.run (fun sw ->
             let port = fresh_port () in
             let handler _conn req _body =
               let path = Cohttp.Request.uri req |> Uri.path in
               if String.ends_with ~suffix:"/cachedContents" path
               then (
                 Eio.Time.sleep env#clock 0.09;
                 Cohttp_eio.Server.respond_string
                   ~status:`OK
                   ~body:{|{"name":"cachedContents/partial-1","expireTime":"2099-01-01T00:00:00Z"}|}
                   ())
               else (
                 Eio.Time.sleep env#clock 0.12;
                 let resp_json =
                   {|{"candidates":[{"content":{"role":"model","parts":[{"text":"too-slow"}]},"finishReason":"STOP"}]}|}
                 in
                 let body = if stream then "data: " ^ resp_json ^ "\n\n" else resp_json in
                 Cohttp_eio.Server.respond_string ~status:`OK ~body ())
             in
             let socket =
               Eio.Net.listen env#net ~sw ~backlog:8 ~reuse_addr:true
                 (`Tcp (Eio.Net.Ipaddr.V4.loopback, port))
             in
             let server = Cohttp_eio.Server.make ~callback:handler () in
             Eio.Fiber.fork ~sw (fun () ->
               Cohttp_eio.Server.run socket server ~on_error:(fun _ -> ()));
             let config =
               Provider_config.make
                 ~kind:Provider_config.Gemini
                 ~model_id:"fixture-gemini"
                 ~base_url:(Printf.sprintf "http://127.0.0.1:%d/v1beta" port)
                 ~api_key:"fixture-key"
                 ~system_prompt:large_system
                 ~explicit_context_cache_ttl_s:300
                 ~model_capabilities_override:Capabilities.gemini_capabilities
                 ()
             in
             if stream
             then (
               let res =
                 (Complete.complete_stream
                    ~sw
                    ~net:env#net
                    ~clock:env#clock
                    ~first_event_timeout_s:0.15
                    ~config
                    ~messages
                    ~on_event:(fun _ -> ())
                    ())
                   .Llm_provider.Completion_outcome.result
               in
               match res with
               | Error (Http_client.TimeoutError { phase = Http_client.First_token; _ }) -> ()
               | _ -> fail "stream: expected First_token TimeoutError from deducted budget")
             else (
               let res =
                 (Complete.complete
                    ~sw
                    ~net:env#net
                    ~clock:env#clock
                    ~body_timeout_s:0.15
                    ~config
                    ~messages
                    ())
                   .Llm_provider.Completion_outcome.result
               in
               match res with
               | Error (Http_client.TimeoutError { phase = Http_client.Non_streaming_body; _ }) -> ()
               | _ -> fail "sync: expected Non_streaming_body TimeoutError from deducted budget");
             Eio.Switch.fail sw Exit)
         with Exit -> ()))
    [ false; true ];
  Gemini_context_cache.clear_for_tests ()
;;

let exercise_token_usage ?response_id ?decode_rate ?stream_input ?cache_priced ?lifetimes ?prefill_ms ?prefill_hit ?cache_evidence
    ?models ?reasoning ?compatibility ?cache ?reported_cache stream label config_of body expected =
    Eio_main.run (fun env ->
      try Eio.Switch.run (fun sw ->
        let url = start_mock_server ~sw ~net:env#net body in
        let config = config_of url in
        let reports = ref [] and prefill = ref None in
        let last_delta = ref None in
        let replay =
          if stream && (Option.is_some stream_input || Option.is_some cache_priced
                        || Option.is_some cache_evidence)
          then Some (Complete_stream_acc.create_stream_acc ())
          else None
        in
        let metrics =
          { Metrics.noop with on_token_usage = (fun reading -> reports := reading :: !reports) }
        in
        let outcome =
          if stream then
            Complete.complete_stream ~sw ~net:env#net ~config ~messages ~metrics
              ~on_telemetry:(function
                | Telemetry_event.Prefill_complete { cache_hit; _ } -> prefill := Some cache_hit
                | _ -> ())
              ~on_event:(fun event ->
                Option.iter (fun acc -> Complete_stream_acc.accumulate_event acc event) replay;
                match event with
                | Types.MessageDelta { usage = Some delta; _ } -> last_delta := Some delta
                | _ -> ()) ()
          else Complete.complete ~sw ~net:env#net ~config ~messages ~metrics ()
        in
        (match outcome.Completion_outcome.result with
         | Error _ -> failf "%s failed to complete" label
         | Ok response ->
           Option.iter (fun id -> check string (label ^ " id") id response.id) response_id;
           Option.iter (fun rate ->
             check (option (float 1e-8)) (label ^ " decoder rate") rate
               (Option.bind response.telemetry (fun t ->
                  Option.bind t.timings (fun timings -> timings.predicted_per_second))))
             decode_rate;
           let verify_pricing source (response : Types.api_response) expected =
             let pricing : Pricing.pricing =
               { input_per_million = 1.; output_per_million = 1.; long_context = None
               ; cache_write_multiplier = Some 1.25; cache_write_1h_multiplier = Some 2.
               ; cache_write_12h_multiplier = None; cache_read_multiplier = Some 0.1 }
             in
             let usage = Option.get response.usage in
             let cost = Pricing.estimate_cost ~pricing ~cache_writes:Provider_default
               ~input_tokens:usage.input_tokens ~output_tokens:usage.output_tokens
               ~cache_creation_input_tokens:usage.cache_creation_input_tokens
               ~cache_read_input_tokens:usage.cache_read_input_tokens
               ?cache_write_breakdown:(Option.bind response.telemetry (fun t -> t.cache_write_breakdown))
               () in
             match cost with
             | Pricing.Estimated _ -> check bool (label ^ source ^ " priced") expected true
             | Pricing.Incomplete missing ->
               check bool (label ^ source ^ " unpriced cache writes") true
                 (not expected && missing = [ Pricing.Cache_creation ])
           in
           Option.iter (verify_pricing " response" response) cache_priced;
           Option.iter (fun acc ->
             let counts = Option.map (fun (u : Types.api_usage) ->
               (u.input_tokens, u.output_tokens),
               (u.cache_creation_input_tokens, u.cache_read_input_tokens)) in
             match Complete_stream_acc.finalize_stream_acc acc with
             | Error _ -> failf "%s could not replay the delivered events" label
             | Ok replayed ->
               check (option (pair (pair int int) (pair int int))) (label ^ " replay")
                 (counts response.usage) (counts replayed.usage);
               let observed (r : Types.api_response) =
                 Types.reported_cache_creation_input_tokens r,
                 Types.reported_cache_read_input_tokens r
               in
               check (pair (option int) (option int)) (label ^ " replay cache evidence")
                 (observed response) (observed replayed);
               Option.iter (fun expected ->
                 verify_pricing " replay" replayed expected;
                 let breakdown (r : Types.api_response) =
                   Option.bind r.telemetry (fun t -> t.cache_write_breakdown)
                 in
                 check bool (label ^ " cache allocation replays") true
                   (breakdown response = breakdown replayed)) cache_priced) replay;

           Option.iter (fun expected ->
             check (option int) (label ^ " stream inclusive input") (Some expected)
               (Option.bind !last_delta (fun (d : Types.delta_usage) -> d.input_tokens))) stream_input;
           Option.iter (fun expected ->
             let breakdown = Option.map (fun (b : Types.cache_write_breakdown) ->
               b.provider_default_input_tokens, b.one_hour_input_tokens) in
             let verify source actual =
               check (option (pair int int)) (label ^ " lifetimes " ^ source) (Some expected)
                 (breakdown actual)
             in
             verify "delta" (Option.bind !last_delta (fun (d : Types.delta_usage) -> d.cache_write_breakdown));
             verify "response" (Option.bind response.telemetry (fun t -> t.cache_write_breakdown)))
             lifetimes;
           Option.iter (fun expected ->
             check (option (float 1e-9)) (label ^ " retained prefill") (Some expected)
               (Option.bind response.telemetry (fun t -> t.prefill_ms))) prefill_ms;
           Option.iter (fun hit -> check (option (option bool)) (label ^ " prefill") (Some hit) !prefill)
             prefill_hit;
           check (list (pair (option int) (option int))) label expected
             (List.map (fun (r : Metrics.token_usage) -> r.input_tokens, r.output_tokens) !reports);
           Option.iter (fun expected ->
             check (option (pair (option int) (option int))) (label ^ " cache evidence")
               (Some expected)
               (Option.bind response.telemetry (fun t ->
                  Option.map (fun (r : Types.reported_cache_usage) ->
                    r.cache_creation_input_tokens, r.cache_read_input_tokens)
                    t.reported_cache_usage))) cache_evidence;
           Option.iter (fun (observed, attributed) ->
             match !reports with
             | [r] ->
               check string (label ^ " request") config.model_id r.model_id;
               check (option bool) (label ^ " mode") (Some stream) r.request_stream;
               check (option string) (label ^ " usage model") observed r.response_model;
               check (option string) (label ^ " attribution model") attributed
                 (Types.reported_model_id response)
             | _ -> failf "%s expected one report" label) models;
           check (option int) (label ^ " reasoning") reasoning
             (Option.bind response.telemetry (fun t -> t.reasoning_tokens));
           check (option (pair int int)) (label ^ " provider total agrees") None
             (Option.bind response.telemetry (fun t -> t.total_token_mismatch));
           Option.iter (fun n ->
             check (option int) (label ^ " observed cache") (Some n)
               (Types.reported_cache_read_input_tokens response)) reported_cache;
           Option.iter (fun expected_usage ->
             check (option (pair int int)) (label ^ " compatibility usage") expected_usage
               (Option.map (fun (u : Types.api_usage) -> u.input_tokens, u.output_tokens)
                  response.usage)) compatibility;
           Option.iter (fun n ->
             check (option int) (label ^ " cached input") (Some n)
               (Option.map (fun (u : Types.api_usage) -> u.cache_read_input_tokens)
                  response.usage)) cache);
        Eio.Switch.fail sw Exit)
      with Exit -> ())
;;

let test_ollama_stream_model () =
  let config base_url =
    Provider_config.make ~kind:Provider_config.Ollama ~model_id:"local-alias" ~base_url ()
  in
  let body = {|{"model":"local-release","done":false,"message":{"role":"assistant","content":"ok"}}
{"model":"local-release","done":true,"done_reason":"stop","message":{"role":"assistant","content":""},"eval_count":3}
|} in
  let reported = Some "local-release" in
  exercise_token_usage ~models:(reported, reported) true "Ollama model" config body [ None, Some 3 ]
;;

let test_timing_only_frame_does_not_start_an_answer () =
  let body =
    {|data: {"id":"before","model":"m","choices":[],"timings":{"predicted_per_second":4}}

data: {"id":"actual","model":"m","choices":[{"index":0,"delta":{"content":"ok"},"finish_reason":"stop"}],"usage":{"completion_tokens":1}}

data: [DONE]

|}
  in
  exercise_token_usage ~response_id:"actual" ~decode_rate:(Some 4.) true "timing-only"
    make_openai_config body [ None, Some 1 ]
;;

let test_chat_stream_model () =
  let wire first second =
    "data: {" ^ first ^ {|"choices":[{"index":0,"delta":{"content":"ok"},"finish_reason":"stop"}]}

data: {|} ^ second ^ {|"choices":[],"usage":{"completion_tokens":3}}

data: [DONE]

|} in
  let exercise config label first second observed =
    exercise_token_usage ~models:(observed, None) true label config (wire first second)
      [ None, Some 3 ]
  in
  List.iter (fun config ->
    exercise config "late model" {|"id":"c",|} {|"model":"late",|} (Some "late");
    exercise config "model without id" {|"model":"early",|} "" (Some "early");
    exercise config "blank model" "" {|"model":"  ",|} None)
    [ make_openai_config; glm_config ]
;;

let test_conflicting_stream_model () =
  let body = {|data: {"id":"c","model":"one","choices":[{"index":0,"delta":{"content":"ok"},"finish_reason":"stop"}]}

data: {"id":"c","model":"two","choices":[],"usage":{"completion_tokens":3}}

data: {"id":"c","model":"one","choices":[],"usage":{"completion_tokens":3}}

data: [DONE]

|} in
  exercise_token_usage ~models:(None, None) true "model disagreement" make_openai_config body
    [ None, Some 3 ]
;;

let test_ambiguous_chat_model () =
  let body = {|data: {"id":"c","model":"one","model":"two","choices":[{"index":0,"delta":{"content":"ok"},"finish_reason":"stop"}]}

data: {"id":"c","choices":[],"usage":{"completion_tokens":3}}

data: [DONE]

|} in
  exercise_token_usage ~models:(None, None) true "duplicate model" make_openai_config body
    [ None, Some 3 ]
;;

let test_empty_choice_model () =
  let body = {|data: {"model":"two","choices":[]}

data: {"id":"c","model":"one","choices":[{"index":0,"delta":{"content":"ok"},"finish_reason":"stop"}]}

data: {"id":"c","choices":[],"usage":{"completion_tokens":3}}

data: [DONE]

|} in
  exercise_token_usage ~models:(None, None) true "empty choice conflict" glm_config body
    [ None, Some 3 ]
;;

let test_ambiguous_ollama_model () =
  let config base_url =
    Provider_config.make ~kind:Provider_config.Ollama ~model_id:"local-alias" ~base_url ()
  in
  let body = {|{"model":"one","model":"two","done":false,"message":{"role":"assistant","content":"ok"}}
{"model":"one","done":true,"done_reason":"stop","message":{"role":"assistant","content":""},"eval_count":3}
|} in
  exercise_token_usage ~models:(None, None) true "duplicate Ollama model" config body
    [ None, Some 3 ]
;;

let test_terminal_response_model () =
  let body progress = {|event: response.created
data: {"type":"response.created","response":{"id":"resp-1","status":"in_progress"}}

|} ^ progress ^ responses_sse_frame_text_delta "ok" ^
    {|event: response.completed
data: {"type":"response.completed","response":{"id":"resp-1","model":"terminal","status":"completed","output":[{"id":"msg_1","type":"message","role":"assistant","content":[{"type":"output_text","text":"ok"}]}],"usage":{"output_tokens":3}}}

|} in
  let exercise label progress observed =
    exercise_token_usage ~models:(observed, None) true label
      (make_config ~kind:Provider_config.OpenAI_compat ~request_path:"/v1/responses")
      (body progress) [ None, Some 3 ]
  in
  let progress status id model =
    Printf.sprintf
      {|event: response.%s
data: {"type":"response.%s","response":{"id":"%s","model":"%s","status":"%s","usage":{"input_tokens":42}}}

|} status status id model status
  in
  exercise "Responses terminal model" "" (Some "terminal");
  exercise "progress conflict" (progress "in_progress" "resp-1" "other") None;
  exercise "queued conflict" (progress "queued" "resp-1" "other") None;
  exercise "matching progress" (progress "in_progress" "resp-1" "terminal") (Some "terminal");
  exercise "unrelated progress" (progress "in_progress" "other-id" "other") (Some "terminal")
;;

let test_chat_cache_observations stream () =
  let exercise label details expected =
    let body =
      let usage = {|{"prompt_tokens":10,"completion_tokens":2|} ^ details ^ "}" in
      if stream then
        {|data: {"id":"c","model":"m","choices":[{"index":0,"delta":{"content":"ok"},"finish_reason":"stop"}]}

data: {"id":"c","model":"m","choices":[],"timings":{"cache_n":6},"usage":|} ^ usage ^
        "}\n\ndata: [DONE]\n\n"
      else
        {|{"id":"c","model":"m","choices":[{"index":0,"message":{"role":"assistant","content":"ok"},"finish_reason":"stop"}],"timings":{"cache_n":6},"usage":|} ^ usage ^ "}"
    in
    exercise_token_usage ~cache_evidence:expected stream label make_openai_config body
      [ Some 10, Some 2 ]
  in
  exercise "timing only" "" (None, Some 6);
  exercise "explicit zeros" {|,"prompt_tokens_details":{"cached_tokens":0,"cache_write_tokens":0}|}
    (Some 0, Some 0);
  exercise "negative explicit counters"
    {|,"prompt_tokens_details":{"cached_tokens":-1,"cache_write_tokens":-2}|} (None, None);
  exercise "duplicate cached count"
    {|,"prompt_tokens_details":{"cached_tokens":0,"cached_tokens":6}|} (None, None);
  exercise "invalid explicit alias"
    {|,"prompt_cache_hit_tokens":"no","prompt_tokens_details":{"cached_tokens":6}|} (None, None)
;;

let test_split_chat_cache () =
  let run label first last tokens expected =
    let body =
      {|data: {"id":"c","model":"m","choices":[{"index":0,"delta":{"content":"ok"},"finish_reason":"stop"}]|}
      ^ first ^ "}\n\ndata: {\"id\":\"c\",\"model\":\"m\",\"choices\":[]," ^ last ^
      "}\n\ndata: [DONE]\n\n"
    in
    exercise_token_usage ~cache_priced:true ~cache_evidence:(None, expected)
      ~cache:(Option.value expected ~default:0) true label make_openai_config body [ tokens, Some 2 ]
  in
  run "explicit miss before timing"
    {|,"usage":{"prompt_tokens":10,"prompt_tokens_details":{"cached_tokens":0}}|}
    {|"timings":{"cache_n":6},"usage":{"prompt_tokens":10,"completion_tokens":2}|} (Some 10) (Some 0);
  run "timing lacks denominator" {|,"timings":{"cache_n":0}|}
    {|"usage":{"completion_tokens":2}|} None None;
  run "timing over prompt" {|,"timings":{"cache_n":11}|}
    {|"usage":{"prompt_tokens":10,"completion_tokens":2}|} (Some 10) None;
  run "split timing" {|,"timings":{"cache_n":6}|}
    {|"usage":{"prompt_tokens":10,"completion_tokens":2}|} (Some 10) (Some 6)
;;

let chat_after_done trailer verify =
  let body =
    {|data: {"id":"c","model":"m","choices":[{"index":0,"delta":{"content":"ok"},"finish_reason":"stop"}],"usage":{"prompt_tokens":10,"completion_tokens":2}}

data: [DONE]

data: |} ^ trailer ^ "\n\n"
  in
  Eio_main.run @@ fun env ->
  try Eio.Switch.run @@ fun sw ->
    let url = start_mock_server ~sw ~net:env#net body in
    let replay = Complete_stream_acc.create_stream_acc () in
    let after_stop = ref false in
    let on_event event =
      if Complete_stream_acc.message_stopped replay then after_stop := true;
      Complete_stream_acc.accumulate_event replay event
    in
    let result = Complete.complete_stream ~sw ~net:env#net ~config:(make_openai_config url)
        ~messages ~on_event () in
    check bool "delivered MessageStop" true (Complete_stream_acc.message_stopped replay);
    verify !after_stop result.Completion_outcome.result (Complete_stream_acc.finalize_stream_acc replay);
    Eio.Switch.fail sw Exit
  with Exit -> ()
;;

let test_timing_after_done () =
  (* The closed event log describes what was known at MessageStop. Keep
     the trailing timing in the returned receipt without reopening the log
     or holding back the stop until the socket drains. *)
  let verify after_stop result replay =
    match result, replay with
    | Ok response, Ok events ->
      check bool "no event after MessageStop" false after_stop;
      check (option int) "not reported at stop" None (Types.reported_cache_read_input_tokens events);
      check (option int) "timing on final receipt" (Some 6)
        (Types.reported_cache_read_input_tokens response);
      check (option int) "cache on returned usage" (Some 6)
        (Option.map (fun (u : Types.api_usage) -> u.cache_read_input_tokens) response.usage)
    | _ -> fail "a timing after DONE lost the completed response"
  in
  List.iter (fun trailer -> chat_after_done trailer verify)
    [ {|{"choices":[],"timings":{"cache_n":6}}|}
    ; {|{"choices":[],"usage":{},"timings":{"cache_n":6}}|}
    ; {|{"choices":[],"usage":null,"timings":{"cache_n":6}}|} ]
;;

let test_message_after_done () =
  let verify trailer _ result _ =
    match result with
    | Error _ -> ()
    | Ok _ -> failf "accepted a message after DONE: %s" trailer
  in
  List.iter (fun trailer -> chat_after_done trailer (verify trailer))
    [ {|{"choices":[],"usage":{"completion_tokens":0},"timings":{"cache_n":6}}|}
    ; {|{"choices":[],"usage":{},"usage":{"completion_tokens":0}}|}
    ; {|{"choices":[],"usage":null,"usage":{"completion_tokens":0}}|}
    ; {|{"choices":[],"usage":{},"choices":[{"index":0,"delta":{"content":"late"}}]}|}
    ; {|{"choices":[{"index":0,"delta":{"content":"late"}}]}|} ]
;;

let test_last_cache_frame () =
  let run start last expected =
    let body =
      {|data: {"id":"c","model":"m","choices":[{"index":0,"delta":{"content":"ok"},"finish_reason":"stop"}],"usage":{"prompt_tokens":10,"completion_tokens":2,|}
      ^ start ^ "}}\n\ndata: {\"id\":\"c\",\"model\":\"m\",\"choices\":[]," ^ last ^
      "}\n\ndata: [DONE]\n\n"
    in
    exercise_token_usage ~cache_priced:true ~cache_evidence:(None, expected)
      ~cache:(Option.value expected ~default:0) true "final cache reading"
      make_openai_config body [ Some 10, Some 2 ]
  in
  run {|"prompt_tokens_details":{}|} {|"timings":{"cache_n":6}|} (Some 6);
  run {|"prompt_tokens_details":{"cached_tokens":6}|}
    {|"usage":{"prompt_tokens_details":{"cached_tokens":-1}}|} None;
  run {|"prompt_tokens_details":{"cached_tokens":6}|}
    {|"usage":{"prompt_tokens_details":{"cached_tokens":0}}|} (Some 0)
;;

let test_sparse_timing_observations () =
  let run ?prefill_ms ?prefill_hit timing expected =
    let body =
      {|data: {"id":"c","model":"m","choices":[{"index":0,"delta":{"content":"ok"},"finish_reason":"stop"}],"usage":{"prompt_tokens":10},|} ^
      timing ^ "}\n\n" ^
      {|data: {"id":"c","model":"m","choices":[],"timings":{"predicted_n":2},"usage":{"completion_tokens":2}}

data: [DONE]

|} in
    exercise_token_usage ?prefill_ms ?prefill_hit ~cache_evidence:(None, expected) true "cache timing"
      make_openai_config body [ Some 10, Some 2 ]
  in
  run ~prefill_ms:1.0 ~prefill_hit:(Some true)
    {|"timings":{"cache_n":6,"prompt_n":4,"prompt_ms":1}|} (Some 6);
  run {|"timings":{"cache_n":6,"cache_n":0}|} None;
  run {|"timings":{"cache_n":6},"timings":{"cache_n":0}|} None
;;

let test_prefill_explicit_miss () =
  let body =
    {|data: {"id":"c","model":"m","choices":[{"index":0,"delta":{"content":"ok"},"finish_reason":"stop"}],"usage":{"prompt_tokens":10,"completion_tokens":2,"prompt_tokens_details":{"cached_tokens":0}},"timings":{"cache_n":6,"prompt_n":4,"prompt_ms":1}}

data: [DONE]

|} in
  exercise_token_usage ~prefill_hit:(Some false) ~cache_evidence:(None, Some 0) true "explicit miss"
    make_openai_config body [ Some 10, Some 2 ];
  let unmeasured =
    {|data: {"id":"c","model":"m","choices":[{"index":0,"delta":{"content":"ok"},"finish_reason":"stop"}],"usage":{"prompt_tokens":10,"completion_tokens":2},"timings":{"prompt_n":4,"prompt_ms":1}}

data: [DONE]

|} in
  exercise_token_usage ~prefill_hit:None ~cache_evidence:(None, None) true "cache unreported"
    make_openai_config unmeasured [ Some 10, Some 2 ]
;;

let test_cumulative_anthropic_cache () =
  let run delta expected tokens =
    let body =
      {|event: message_start
data: {"type":"message_start","message":{"id":"id","model":"m","usage":{"input_tokens":3,"cache_read_input_tokens":5}}}

event: content_block_start
data: {"type":"content_block_start","index":0,"content_block":{"type":"text","text":"ok"}}

event: content_block_stop
data: {"type":"content_block_stop","index":0}

event: message_delta
data: {"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":|} ^ delta ^ "}" ^
      {|

event: message_stop
data: {"type":"message_stop"}

|}
    in
    exercise_token_usage ~cache_evidence:(None, expected) ~cache:(Option.value ~default:0 expected)
      ~stream_input:tokens ~compatibility:(Some (tokens, 2)) true "cumulative Anthropic"
      (fun url -> make_config url) body [ Some tokens, Some 2 ]
  in
  run {|{"input_tokens":4,"output_tokens":2}|} (Some 5) 9;
  run {|{"output_tokens":2,"cache_read_input_tokens":0}|} (Some 0) 3;
  run {|{"output_tokens":2,"cache_read_input_tokens":-1}|} (Some 5) 8
;;

let exercise_anthropic_writes ?(middle = []) ?reported ?lifetimes ~start ~update ~total ~priced () =
  let intermediate =
    List.map (fun fields ->
      {|event: message_delta
data: {"type":"message_delta","delta":{},"usage":{|} ^ fields ^ "}}\n\n") middle
    |> String.concat ""
  in
  let body =
    {|event: message_start
data: {"type":"message_start","message":{"id":"id","model":"m","usage":{"input_tokens":3,|}
    ^ start ^ "}}}" ^
    {|

event: content_block_start
data: {"type":"content_block_start","index":0,"content_block":{"type":"text","text":"ok"}}

event: content_block_stop
data: {"type":"content_block_stop","index":0}

|} ^ intermediate ^
    {|event: message_delta
data: {"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":2,|}
    ^ update ^ "}}" ^
    {|

event: message_stop
data: {"type":"message_stop"}

|}
  in
  let tokens = 3 + total in
  exercise_token_usage ~stream_input:tokens ?lifetimes ~cache_priced:priced
    ~cache_evidence:(Option.value reported ~default:(Some total), None) ~compatibility:(Some (tokens, 2))
    true "Anthropic lifetimes" (fun url -> make_config url) body [ Some tokens, Some 2 ]
;;

let exercise_anthropic_lifetimes ?middle ?reported ~start ~update ~total ~priced lifetimes =
  exercise_anthropic_writes ?middle ?reported ~lifetimes ~start ~update ~total ~priced ()
;;

let test_anthropic_start_only_cache_evidence () =
  let run fields cache_evidence =
    let body =
      {|event: message_start
data: {"type":"message_start","message":{"id":"id","model":"m","usage":{"input_tokens":3,"output_tokens":0,|}
      ^ fields ^ "}}}" ^
      {|

event: content_block_start
data: {"type":"content_block_start","index":0,"content_block":{"type":"text","text":"ok"}}

event: content_block_stop
data: {"type":"content_block_stop","index":0}

event: message_delta
data: {"type":"message_delta","delta":{"stop_reason":"end_turn"}}

event: message_stop
data: {"type":"message_stop"}

|}
    in
    exercise_token_usage ~cache_evidence ~cache_priced:true true "start-only cache evidence"
      (fun url -> make_config url) body [ Some 3, Some 0 ]
  in
  run {|"cache_read_input_tokens":0|} (None, Some 0);
  run {|"cache_creation_input_tokens":0|} (Some 0, None)
;;

let test_repeated_anthropic_prelude () =
  let start =
    {|event: message_start
data: {"type":"message_start","message":{"id":"id","model":"m","usage":{"input_tokens":3,"output_tokens":0,"cache_read_input_tokens":0}}}

|} in
  let body = start ^
    {|event: message_delta
data: {"type":"message_delta","delta":{},"usage":{"cache_read_input_tokens":5}}

|} ^ start ^
    {|event: content_block_start
data: {"type":"content_block_start","index":0,"content_block":{"type":"text","text":"ok"}}

event: content_block_stop
data: {"type":"content_block_stop","index":0}

event: message_delta
data: {"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":2}}

event: message_stop
data: {"type":"message_stop"}

|} in
  exercise_token_usage ~cache_evidence:(None, Some 5) ~compatibility:(Some (8, 2))
    true "replayed prelude" (fun url -> make_config url) body [ Some 8, Some 2 ]
;;

let test_prelude_conflicting_cache_evidence () =
  let run config_of frame first second =
    Eio_main.run @@ fun env ->
    try
      Eio.Switch.run @@ fun sw ->
      let url = start_mock_server ~sw ~net:env#net (frame first ^ frame second) in
      let conflicts = ref [] in
      let on_event = function
        | Types.SSEParseFailed { reason; _ } -> conflicts := reason :: !conflicts
        | _ -> ()
      in
      let outcome = Complete.complete_stream ~sw ~net:env#net ~config:(config_of url)
        ~messages ~on_event () in
      (match outcome.Llm_provider.Completion_outcome.result with
       | Ok _ -> fail "different start evidence was accepted as a replay"
       | Error _ -> check (list string) "one typed conflict"
           [ "message_start_conflict" ] !conflicts);
      Eio.Switch.fail sw Exit
    with Exit -> ()
  in
  let anthropic cache =
    {|event: message_start
data: {"type":"message_start","message":{"id":"id","model":"m","usage":{"input_tokens":3,|}
    ^ cache ^ "}}}\n\n"
  in
  run (fun url -> make_config url) anthropic
    {|"cache_creation":{"ephemeral_5m_input_tokens":5}|}
    {|"cache_creation":{"ephemeral_1h_input_tokens":5}|};
  let responses cache =
    {|event: response.created
data: {"type":"response.created","response":{"id":"resp-prelude-1","model":"gpt-5.5","status":"in_progress","usage":{"input_tokens":7,"input_tokens_details":{|}
    ^ cache ^ "}}}}\n\n"
  in
  run (make_config ~kind:Provider_config.OpenAI_compat ~request_path:"/v1/responses")
    responses "" {|"cached_tokens":0|}
;;

let test_chat_ambiguous_terminal_usage () =
  let body =
    {|data: {"id":"c","model":"m","choices":[{"index":0,"delta":{"content":"ok"},"finish_reason":"stop"}],"usage":{"prompt_tokens":10,"prompt_tokens_details":{"cache_write_tokens":5}}}

data: {"id":"c","model":"m","choices":[],"usage":null,"usage":{"completion_tokens":2}}

data: [DONE]

|} in
  exercise_token_usage ~cache_evidence:(None, None) ~cache_priced:false true
    "ambiguous Chat usage" make_openai_config body []
;;

let test_responses_terminal_cache ~usage ~valid () =
  let body =
    {|event: response.created
data: {"type":"response.created","response":{"id":"resp-prelude-1","model":"gpt-5.5","status":"in_progress","usage":{"input_tokens":7,"input_tokens_details":{"cached_tokens":5}}}}

|} ^ responses_sse_frame_text_delta "ok" ^
    {|event: response.completed
data: {"type":"response.completed","response":{"id":"resp-prelude-1","model":"gpt-5.5","status":"completed","output":[{"id":"msg_1","type":"message","role":"assistant","content":[{"type":"output_text","text":"ok"}]}],|}
    ^ usage ^ "}}\n\n" in
  let input, read = if valid then Some 7, Some 5 else None, None in
  exercise_token_usage ~cache_evidence:(None, read) ~cache_priced:valid true
    "Responses terminal usage"
    (make_config ~kind:Provider_config.OpenAI_compat ~request_path:"/v1/responses")
    body (if valid then [ input, None ] else [])
;;

let test_corrected_anthropic_write () =
  exercise_anthropic_writes ~start:{|"cache_creation_input_tokens":-1|}
    ~update:{|"cache_creation_input_tokens":10|} ~total:10 ~priced:true ()
;;

let test_rejected_anthropic_write () =
  exercise_anthropic_writes ~start:{|"cache_creation_input_tokens":-1|}
    ~update:{|"cache_creation_input_tokens":-1|} ~total:0 ~reported:None ~priced:false ()
;;

let test_split_anthropic_lifetimes () =
  exercise_anthropic_lifetimes
    ~start:{|"cache_creation":{"ephemeral_5m_input_tokens":5}|}
    ~update:{|"cache_creation":{"ephemeral_1h_input_tokens":7}|}
    ~total:12 ~priced:true (5, 7)
;;

let test_new_anthropic_lifetimes () =
  exercise_anthropic_lifetimes
    ~start:{|"cache_creation_input_tokens":0|}
    ~update:{|"cache_creation":{"ephemeral_5m_input_tokens":5,"ephemeral_1h_input_tokens":7}|}
    ~total:12 ~priced:true (5, 7)
;;

let cache_write_snapshot = {|"cache_creation_input_tokens":10|}
let invalid_cache_bucket = {|"cache_creation":{"ephemeral_1h_input_tokens":-1}|}

let masked_lifetimes =
  [ {|"cache_creation":{"ephemeral_5m_input_tokens":10,"ephemeral_1h_input_tokens":-1}|},
    {|"cache_creation":{"ephemeral_1h_input_tokens":0}|}, (10, 0)
  ; {|"cache_creation":{"ephemeral_5m_input_tokens":-1,"ephemeral_1h_input_tokens":10}|},
    {|"cache_creation":{"ephemeral_5m_input_tokens":0}|}, (0, 10) ]

let test_cache_write_price_sync () =
  let directly ?(total = Some 10) fields priced =
    let body =
      {|{"id":"id","type":"message","model":"m","role":"assistant","content":[{"type":"text","text":"ok"}],"stop_reason":"end_turn","usage":{"input_tokens":3,"output_tokens":2,|}
      ^ fields ^ "}}"
    in
    let input = 3 + Option.value total ~default:0 in
    exercise_token_usage ~cache_priced:priced ~cache_evidence:(total, None)
      ~compatibility:(Some (input, 2)) false "Anthropic lifetime"
      (fun url -> make_config url) body [ Some input, Some 2 ]
  in
  directly cache_write_snapshot true;
  directly ~total:None {|"cache_creation_input_tokens":null,"cache_creation":null|} true;
  directly ~total:(Some 0) {|"cache_creation_input_tokens":0,"cache_creation":null|} true;
  directly (cache_write_snapshot ^ {|,"cache_creation":null|}) true;
  directly {|"cache_creation_input_tokens":null,"cache_creation":{"ephemeral_5m_input_tokens":10}|} true;
  List.iter (fun (fields, _, _) -> directly (cache_write_snapshot ^ "," ^ fields) false)
    masked_lifetimes;
  directly (cache_write_snapshot ^ "," ^ invalid_cache_bucket) false;
  directly (cache_write_snapshot ^ {|,"cache_creation":{"ephemeral_5m_input_tokens":null}|}) false
;;

let test_cache_write_price_start () =
  exercise_anthropic_lifetimes
    ~start:(cache_write_snapshot ^ "," ^ invalid_cache_bucket)
    ~update:cache_write_snapshot ~total:10 ~priced:false (0, 0)
;;

let test_full_bucket_in_start () =
  List.iter (fun (fields, recovery, lifetimes) ->
    let start = cache_write_snapshot ^ "," ^ fields in
    let run update priced =
      exercise_anthropic_lifetimes ~start ~update ~total:10 ~priced lifetimes in
    run start false;
    run cache_write_snapshot false;
    run recovery true)
    masked_lifetimes
;;

let test_full_bucket_in_update () =
  List.iter (fun (fields, recovery, lifetimes) ->
    let update = cache_write_snapshot ^ "," ^ fields in
    exercise_anthropic_lifetimes ~start:cache_write_snapshot ~update ~total:10 ~priced:false lifetimes;
    exercise_anthropic_lifetimes ~start:cache_write_snapshot ~middle:[ update ] ~update:recovery
      ~total:10 ~priced:true lifetimes)
    masked_lifetimes
;;

let test_subtotal_before_invalid_snapshot () =
  exercise_anthropic_lifetimes
    ~start:{|"cache_creation":{"ephemeral_5m_input_tokens":10}|}
    ~update:(cache_write_snapshot ^ "," ^ invalid_cache_bucket) ~total:10 ~priced:false (10, 0)
;;

let test_cache_write_price_delta () =
  exercise_anthropic_lifetimes ~start:cache_write_snapshot
    ~update:invalid_cache_bucket ~total:10 ~priced:false (0, 0);
  exercise_anthropic_lifetimes
    ~start:{|"cache_creation_input_tokens":10,"cache_creation":{"ephemeral_1h_input_tokens":10}|}
    ~update:invalid_cache_bucket ~total:10 ~priced:true (0, 10)
;;

let test_contradictory_anthropic_lifetimes () =
  exercise_anthropic_lifetimes
    ~start:{|"cache_creation_input_tokens":0|}
    ~update:{|"cache_creation_input_tokens":10,"cache_creation":{"ephemeral_5m_input_tokens":5,"ephemeral_1h_input_tokens":2}|}
    ~total:10 ~priced:false (5, 2)
;;

let test_partial_lifetime_preserves_total () =
  exercise_anthropic_lifetimes
    ~start:{|"cache_creation_input_tokens":10,"cache_creation":{"ephemeral_5m_input_tokens":5,"ephemeral_1h_input_tokens":2}|}
    ~update:{|"cache_creation":{"ephemeral_5m_input_tokens":5}|}
    ~total:10 ~priced:false (5, 2);
  exercise_anthropic_lifetimes
    ~start:{|"cache_creation_input_tokens":10|}
    ~update:{|"cache_creation":{"ephemeral_5m_input_tokens":5,"ephemeral_1h_input_tokens":-1}|}
    ~total:10 ~priced:false (5, 0)
;;

let test_invalid_lifetime_preserves_subtotal () =
  exercise_anthropic_lifetimes
    ~start:{|"cache_creation":{"ephemeral_5m_input_tokens":5}|}
    ~update:{|"cache_creation":{"ephemeral_1h_input_tokens":-1}|}
    ~total:5 ~priced:true (5, 0)
;;

let test_fresh_lifetimes_after_flat_count () =
  let refresh middle =
    exercise_anthropic_lifetimes
      ~start:{|"cache_creation_input_tokens":0|}
      ~middle:[ middle ]
      ~update:{|"cache_creation":{"ephemeral_1h_input_tokens":7}|}
      ~total:12 ~priced:true (5, 7)
  in
  refresh {|"cache_creation":{"ephemeral_5m_input_tokens":5}|};
  refresh {|"cache_creation_input_tokens":-1,"cache_creation":{"ephemeral_5m_input_tokens":5}|}
;;

let test_malformed_lifetime_does_not_rollback_sibling () =
  exercise_anthropic_lifetimes
    ~start:{|"cache_creation":{"ephemeral_5m_input_tokens":5}|}
    ~middle:[ {|"cache_creation":{"ephemeral_5m_input_tokens":6,"ephemeral_1h_input_tokens":-1}|} ]
    ~update:{|"cache_creation":{"ephemeral_1h_input_tokens":7}|}
    ~total:13 ~priced:true (6, 7)
;;

let test_valid_lifetimes_after_invalid_flat () =
  exercise_anthropic_lifetimes
    ~start:{|"cache_creation_input_tokens":-1|}
    ~update:{|"cache_creation":{"ephemeral_5m_input_tokens":5,"ephemeral_1h_input_tokens":7}|}
    ~total:12 ~priced:true (5, 7)
;;

let test_bad_flat_after_valid_lifetime () =
  exercise_anthropic_lifetimes
    ~start:{|"cache_creation":{"ephemeral_5m_input_tokens":5}|}
    ~update:{|"cache_creation_input_tokens":-1|}
    ~total:5 ~priced:true (5, 0)
;;

let openai_bad_bucket =
  {|"cache_write_tokens":10,"cache_write_tokens_details":{"ttl_30m_tokens":10,"ttl_12h_tokens":-1}|}

let chat_writes ~start ~update ~priced =
  let body =
    {|data: {"id":"c","model":"m","choices":[{"index":0,"delta":{"content":"ok"},"finish_reason":"stop"}],"usage":{"prompt_tokens":10,"prompt_tokens_details":{|}
    ^ start ^ "}}}" ^
    {|

data: {"id":"c","model":"m","choices":[],"usage":{"completion_tokens":2,"prompt_tokens_details":{|}
    ^ update ^ "}}}\n\ndata: [DONE]\n\n"
  in
  exercise_token_usage ~cache_evidence:(Some 10, None) ~cache_priced:priced
    true "Chat cache update" make_openai_config body [ Some 10, Some 2 ]
;;

let test_nullable_cache_writes () =
  let chat fields priced =
    let body =
      {|{"id":"c","model":"m","choices":[{"index":0,"message":{"role":"assistant","content":"ok"},"finish_reason":"stop"}],"usage":{"prompt_tokens":10,"completion_tokens":2,"prompt_tokens_details":{|}
      ^ fields ^ "}}}"
    in
    exercise_token_usage ~cache_priced:priced false "Chat optional writes"
      make_openai_config body [Some 10, Some 2]
  in
  List.iter (fun fields -> chat fields true)
    [ {|"cache_write_tokens":null,"cache_write_tokens_details":null|}
    ; {|"cache_write_tokens":10,"cache_write_tokens_details":null|}
    ; {|"cache_write_tokens":10,"cache_write_tokens_details":{"ttl_30m_tokens":10,"ttl_12h_tokens":null}|} ];
  List.iter (fun fields -> chat fields false)
    [ {|"cache_write_tokens":null,"cache_write_tokens":null|}
    ; {|"cache_write_tokens_details":null,"cache_write_tokens_details":{}|}
    ; {|"cache_write_tokens":"10"|}
    ; {|"cache_write_tokens_details":{"ttl_12h_tokens":-1}|} ]
;;

let test_nullable_chat_write_stream () =
  let missing = {|"cache_write_tokens":null,"cache_write_tokens_details":null|} in
  chat_writes ~start:{|"cache_write_tokens":10|} ~update:missing ~priced:true;
  chat_writes ~start:openai_bad_bucket ~update:missing ~priced:false;
  chat_writes ~start:missing
    ~update:{|"cache_write_tokens":10,"cache_write_tokens_details":{"ttl_30m_tokens":10,"ttl_12h_tokens":null}|}
    ~priced:true
;;

let test_nullable_anthropic_write_stream () =
  let missing = {|"cache_creation_input_tokens":null,"cache_creation":null|} in
  let full = cache_write_snapshot ^ {|,"cache_creation":{"ephemeral_5m_input_tokens":10}|} in
  exercise_anthropic_lifetimes ~start:missing ~update:full ~total:10 ~priced:true (10, 0);
  exercise_anthropic_lifetimes ~start:full ~middle:[ missing ] ~update:cache_write_snapshot
    ~total:10 ~priced:true (10, 0)
;;

let test_nullable_response_writes () =
  let usage = {|{"input_tokens":12,"output_tokens":3,"input_tokens_details":{"cache_write_tokens":null,"cache_write_tokens_details":null}}|} in
  let body =
    {|{"id":"resp-prelude-1","model":"gpt-5.5","status":"completed","output":[{"id":"msg_1","type":"message","role":"assistant","content":[{"type":"output_text","text":"ok"}]}],"usage":|} ^ usage ^ "}"
  in
  let check stream body =
    exercise_token_usage ~cache_priced:true stream "nullable Responses write"
      (make_config ~kind:Provider_config.OpenAI_compat ~request_path:"/v1/responses")
      body [Some 12, Some 3]
  in
  check false body;
  check true (responses_sse_frame_created ^ responses_sse_frame_text_delta "ok" ^
    "event: response.completed\ndata: {\"type\":\"response.completed\",\"response\":" ^ body ^ "}\n\n")
;;

let test_chat_corrected_total () =
  chat_writes ~start:{|"cache_write_tokens":-1|} ~update:{|"cache_write_tokens":10|} ~priced:true
;;

let test_chat_partial_lifetime () =
  chat_writes ~start:openai_bad_bucket
    ~update:{|"cache_write_tokens_details":{"ttl_30m_tokens":10}|} ~priced:false;
  chat_writes ~start:openai_bad_bucket
    ~update:{|"cache_write_tokens_details":{"ttl_12h_tokens":0}|} ~priced:true
;;

let test_responses_initial_lifetimes () =
  let body =
    {|event: response.created
data: {"type":"response.created","response":{"id":"resp-prelude-1","model":"gpt-5.5","status":"in_progress","usage":{"input_tokens":12,"input_tokens_details":{|}
    ^ openai_bad_bucket ^ "}}}}" ^ "\n\n" ^ responses_sse_frame_text_delta "ok" ^
    {|event: response.completed
data: {"type":"response.completed","response":{"id":"resp-prelude-1","model":"gpt-5.5","status":"completed","output":[{"id":"msg_1","type":"message","role":"assistant","content":[{"type":"output_text","text":"ok"}]}],"usage":{"output_tokens":3}}}

|}
  in
  exercise_token_usage ~cache_evidence:(Some 10, None) ~cache_priced:false true
    "Responses initial pricing evidence"
    (make_config ~kind:Provider_config.OpenAI_compat ~request_path:"/v1/responses")
    body [ Some 12, Some 3 ]
;;

let test_repeated_malformed_total () =
  let refresh middle update =
    exercise_anthropic_lifetimes
      ~start:{|"cache_creation_input_tokens":-1|}
      ~middle ~update ~total:12 ~priced:true (5, 7)
  in
  let short = {|"cache_creation":{"ephemeral_5m_input_tokens":5}|} in
  let long = {|"cache_creation":{"ephemeral_1h_input_tokens":7}|} in
  let invalid = {|"cache_creation_input_tokens":-1|} in
  refresh [ short; invalid ] long;
  refresh [ invalid ^ "," ^ short ] long;
  refresh [ long ] (invalid ^ "," ^ short);
  refresh [ invalid ^ "," ^ long ] (invalid ^ "," ^ short);
  let conflict =
    invalid ^ {|,"cache_creation":{"ephemeral_5m_input_tokens":5,"ephemeral_1h_input_tokens":7}|}
  in
  exercise_anthropic_lifetimes ~start:conflict ~update:conflict
    ~total:0 ~reported:None ~priced:false (5, 7)
;;

let test_chat_invalidates_prior_cache_write () =
  let body =
    {|data: {"id":"c","model":"m","choices":[{"index":0,"delta":{"content":"ok"},"finish_reason":"stop"}],"usage":{"prompt_tokens":10,"prompt_tokens_details":{"cache_write_tokens":5}}}

data: {"id":"c","model":"m","choices":[],"usage":{"completion_tokens":2,"prompt_tokens_details":{"cache_write_tokens":-1}}}

data: [DONE]

|} in
  exercise_token_usage ~cache_evidence:(None, None) ~cache_priced:false true "invalid Chat write"
    make_openai_config body [ Some 10, Some 2 ]
;;

let test_anthropic_cache_observations () =
  let body =
    {|event: message_start
data: {"type":"message_start","message":{"id":"id","model":"m","usage":{"input_tokens":3}}}

event: content_block_start
data: {"type":"content_block_start","index":0,"content_block":{"type":"text","text":"ok"}}

event: content_block_stop
data: {"type":"content_block_stop","index":0}

event: message_delta
data: {"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":2}}

event: message_stop
data: {"type":"message_stop"}

|}
  in
  exercise_token_usage ~cache_evidence:(None, None) true "Anthropic cache omitted"
    (fun url -> make_config url) body [ Some 3, Some 2 ];
  exercise_token_usage ~cache_evidence:(Some 0, Some 0) true "Anthropic cache miss"
    (fun url -> make_config url) (anthropic_sse_response "ok") [ Some 10, Some 5 ]
;;

let test_split_gemini_usage () =
  let body =
    {|data: {"candidates":[{"content":{"role":"model","parts":[{"text":"ok"}]}}],"usageMetadata":{"promptTokenCount":5,"cachedContentTokenCount":2,"toolUsePromptTokenCount":2,"thoughtsTokenCount":3}}

data: {"candidates":[{"content":{"role":"model","parts":[{"text":"."}]},"finishReason":"STOP"}],"usageMetadata":{"candidatesTokenCount":4,"totalTokenCount":14}}

|}
  in
  exercise_token_usage ~reasoning:3 ~cache:2 ~compatibility:(Some (7, 7))
    true "Gemini sparse terminal" gemini_observation_config body [ Some 7, Some 7 ]
;;

let test_replaced_ollama_usage () =
  let run ?reported_cache ?decode_rate label fields compatibility expected =
    let body =
      {|{"model":"qwen3:8b","done":false,"message":{"role":"assistant","content":"ok"},"prompt_eval_count":5,"eval_count":2,"eval_duration":1000000000,"prompt_eval_cached_count":2}
{"model":"qwen3:8b","done":true,"done_reason":"stop","message":{"role":"assistant","content":"."},|}
      ^ fields ^ "}\n"
    in
    exercise_token_usage ?reported_cache ?decode_rate ~compatibility true label
      (fun base_url -> Provider_config.make ~kind:Provider_config.Ollama ~model_id:"qwen3:8b" ~base_url ())
      body expected
  in
  run ~decode_rate:None "invalid last reading replaces earlier counters" {|"eval_count":-1|} None [];
  List.iter (fun fields ->
    run ~decode_rate:None ("unusable cache reading " ^ fields) fields None [])
    [ {|"timings":{"cache_n":-1}|}
    ; {|"prompt_eval_cached_count":null|}
    ; {|"cached_tokens":0.25|}
    ; {|"cache_n":3,"cache_n":3|}
    ; {|"prompt_tokens_details":{"cached_tokens":"7"}|}
    ; {|"timings":{"cache_n":4},"timings":{}|}
    ; {|"timings":{},"timings":{"cache_n":4}|}
    ; {|"prompt_tokens_details":{},"prompt_tokens_details":{"cached_tokens":4}|}
    ; {|"cache_n":2,"timings":{"cache_n":3}|}
    ; {|"cache_n":2,"prompt_eval_cached_count":2|}
    ];
  run ~reported_cache:2 "an envelope alone has no cache observation"
    {|"timings":{},"timings":{},"prompt_tokens_details":null|} (Some (5, 2))
    [ Some 5, Some 2 ];
  run ~reported_cache:4 "matching cache aliases count once"
    {|"prompt_eval_count":5,"cached_tokens":4,"prompt_tokens_details":{"cached_tokens":4}|}
    (Some (5, 0)) [ Some 5, None ];
  run "explicit terminal zero" {|"prompt_eval_count":0,"eval_count":0|} None
    [ Some 0, Some 0 ];
  run ~reported_cache:2 "a timing is not a token reading" {|"eval_duration":20000000|} (Some (5, 2))
    [ Some 5, Some 2 ];
  run ~reported_cache:8 "a cache reading does not report the output"
    {|"timings":{"cache_n":8}|} (Some (8, 0)) [];
  run "a zero cache reading also replaces earlier counters"
    {|"timings":{"cache_n":0}|} None [];
  run ~reported_cache:8 "only the explicit output is measured"
    {|"timings":{"cache_n":8},"eval_count":0|} (Some (8, 0)) [ None, Some 0 ]
;;

let test_split_responses_usage () =
  let body =
    {|event: response.created
data: {"type":"response.created","response":{"id":"resp-prelude-1","model":"gpt-5.5","status":"in_progress","usage":{"input_tokens":7}}}

|} ^ responses_sse_frame_text_delta "ok" ^
    {|event: response.completed
data: {"type":"response.completed","response":{"id":"resp-prelude-1","model":"gpt-5.5","status":"completed","output":[{"id":"msg_1","type":"message","role":"assistant","content":[{"type":"output_text","text":"ok"}]}],"usage":{"output_tokens":3}}}

|}
  in
  exercise_token_usage ~cache_evidence:(None, None) ~compatibility:(Some (7, 3)) true "Responses sparse terminal"
    (make_config ~kind:Provider_config.OpenAI_compat ~request_path:"/v1/responses")
    body [ Some 7, Some 3 ]
;;

let test_reported_token_directions stream () =
  let exercise = exercise_token_usage stream in
  let chat usage =
    if stream then
      {|data: {"id":"c","model":"wire","choices":[{"index":0,"delta":{"content":"ok"},"finish_reason":"stop"}]}

data: {"id":"c","model":"wire","choices":[],"usage":|} ^ usage ^ "}\n\ndata: [DONE]\n\n"
    else
      {|{"id":"c","model":"wire","choices":[{"index":0,"message":{"role":"assistant","content":"ok"},"finish_reason":"stop"}],"usage":|}
      ^ usage ^ "}"
  in
  List.iter (fun (label, fields, expected) ->
    exercise label make_openai_config (chat fields) expected)
    [ "partial", {|{"completion_tokens":4}|}, [ None, Some 4 ]
    ; "cost only", {|{"cost":0.2}|}, []
    ; "both zero", {|{"input_tokens":0,"output_tokens":0}|}, [ Some 0, Some 0 ]
    ; "equal aliases", {|{"prompt_tokens":1,"input_tokens":1}|}, [ Some 1, None ]
    ; "disagreeing aliases", {|{"prompt_tokens":1,"input_tokens":8,"output_tokens":0}|}, [ None, Some 0 ]
    ; "repeated key", {|{"input_tokens":1,"input_tokens":1,"output_tokens":9}|}, [ None, Some 9 ]
    ; "negative", {|{"prompt_tokens":-1,"completion_tokens":0,"completion_tokens_details":{"reasoning_tokens":-1}}|}, [ None, Some 0 ]
    ];
  exercise "GLM" glm_config (chat {|{"prompt_tokens":0}|}) [ Some 0, None ];
  let response =
    {|{"id":"resp-prelude-1","model":"gpt-5.5","status":"completed","output":[{"id":"msg_1","type":"message","role":"assistant","content":[{"type":"output_text","text":"ok"}]}],"usage":{"input_tokens":5,"output_tokens_details":{"reasoning_tokens":-1}}}|}
  in
  let responses = if stream then
      responses_sse_frame_created ^ responses_sse_frame_text_delta "ok"
      ^ "event: response.completed\ndata: {\"type\":\"response.completed\",\"response\":" ^ response ^ "}\n\n"
    else response in
  exercise "Responses"
    (make_config ~kind:Provider_config.OpenAI_compat ~request_path:"/v1/responses")
    responses [ Some 5, None ];
  let ollama = Provider_config.make ~kind:Provider_config.Ollama ~model_id:"qwen3:8b" in
  let done_chunk fields =
    {|{"model":"qwen3:8b","done":true,"done_reason":"stop","message":{"role":"assistant","content":"ok"},|}
    ^ fields ^ "}\n" in
  let local label fields expected =
    exercise label (fun base_url -> ollama ~base_url ()) (done_chunk fields) expected in
  local "Ollama zero" {|"prompt_eval_count":0,"eval_count":0|} [ Some 0, Some 0 ];
  local "Ollama partial" {|"eval_count":0|} [ None, Some 0 ];
  local "Ollama cache" {|"prompt_eval_count":5,"timings":{"cache_n":8}|} [ Some 13, None ];
  let gemini =
    {|{"candidates":[{"content":{"role":"model","parts":[{"text":"ok"}]},"finishReason":"STOP"}],"usageMetadata":{"promptTokenCount":5,"toolUsePromptTokenCount":2}}|}
  in
  exercise "Gemini" gemini_observation_config (if stream then "data: " ^ gemini ^ "\n\n" else gemini)
    [ Some 7, None ];
  if stream then (
    exercise "Anthropic" (fun url -> make_config url) (anthropic_sse_response "ok")
      [ Some 10, Some 5 ];
    exercise "Anthropic missing start output" (fun url -> make_config url)
      {|event: message_start
data: {"type":"message_start","message":{"id":"id","model":"m","usage":{"input_tokens":3,"cache_read_input_tokens":2}}}

event: content_block_start
data: {"type":"content_block_start","index":0,"content_block":{"type":"text","text":"ok"}}

event: content_block_stop
data: {"type":"content_block_stop","index":0}

event: message_delta
data: {"type":"message_delta","delta":{"stop_reason":"end_turn"}}

event: message_stop
data: {"type":"message_stop"}

|} [ Some 5, None ])
  else
    exercise "Anthropic" (fun url -> make_config url)
      {|{"id":"id","model":"m","content":[{"type":"text","text":"ok"}],"stop_reason":"end_turn","usage":{"input_tokens":3,"output_tokens":-1,"cache_read_input_tokens":2}}|}
      [ Some 5, None ]
;;

let test_ollama_kv_cache_telemetry_sync_and_stream () =
  let cases =
    [ "native prefix hit", 11, ["prompt_eval_cached_count", `Int 8], 11, Some 8, Some 3
    ; "native full hit", 11, ["prompt_eval_cached_count", `Int 11], 11, Some 11, Some 0
    ; "reported zero", 11, ["prompt_eval_cached_count", `Int 0], 11, Some 0, Some 11
    ; "unreported cache", 11, [], 11, None, Some 11
    ; "invalid count with measured cache", -1, ["prompt_eval_cached_count", `Int 200], 200, Some 200, None
    ; "llama.cpp timings", 50, ["timings", `Assoc ["cache_n", `Int 120]], 170, Some 120, Some 50
    ; "compatible inclusive count", 100, ["prompt_tokens_details", `Assoc ["cached_tokens", `Int 60]], 100, Some 60, Some 40
    ] in
  let exercise stream (label, wire_count, cache_fields, total, cached, evaluated) =
    Eio_main.run (fun env ->
      try Eio.Switch.run (fun sw ->
        let terminal = Yojson.Safe.to_string (`Assoc
          ([ "model", `String "qwen3:8b"; "done", `Bool true; "done_reason", `String "stop"
           ; "message", `Assoc ["role", `String "assistant"; "content", `String "ok"]
           ; "prompt_eval_count", `Int wire_count; "prompt_eval_duration", `Int 400_000_000
           ; "eval_count", `Int 15; "eval_duration", `Int 300_000_000 ] @ cache_fields)) in
        let body =
          if stream then
            {|{"model":"qwen3:8b","message":{"role":"assistant","content":"hi"},"done":false}|}
            ^ "\n" ^ terminal ^ "\n"
          else terminal in
        let endpoint = start_mock_server ~sw ~net:env#net body in
        let config = Provider_config.make ~kind:Provider_config.Ollama ~model_id:"qwen3:8b" ~base_url:endpoint () in
        let delta = ref None and prefill = ref None in
        let outcome =
          if stream then
            Complete.complete_stream ~sw ~net:env#net ~config ~messages
              ~on_telemetry:(function
                | Telemetry_event.Prefill_complete { prompt_eval_tokens; cache_hit; _ } ->
                  prefill := Some (prompt_eval_tokens, cache_hit)
                | _ -> ())
              ~on_event:(function
                | Types.MessageDelta { usage = Some u; _ } -> delta := Some (u.input_tokens, u.cache_read_input_tokens)
                | _ -> ()) ()
          else Complete.complete ~sw ~net:env#net ~config ~messages () in
        (match outcome.Llm_provider.Completion_outcome.result with
         | Error _ -> failf "ollama %s failed" label
         | Ok resp ->
           let usage = match resp.Types.usage with Some u -> u | None -> fail (label ^ " missing usage") in
           check int (label ^ " total input") total usage.input_tokens;
           check int (label ^ " cached input") (Option.value ~default:0 cached) usage.cache_read_input_tokens;
           check int (label ^ " output") 15 usage.output_tokens;
           check (option int) (label ^ " reported cache") cached (Types.reported_cache_read_input_tokens resp);
           let timings = match Option.bind resp.Types.telemetry (fun t -> t.Types.timings) with
             | Some t -> t | None -> fail (label ^ " missing timings") in
           check (option int) (label ^ " fresh prefill tokens") evaluated timings.prompt_n;
           check (option int) (label ^ " cache timing") cached timings.cache_n;
           check (option (float 0.000001)) (label ^ " prefill tokens per second")
             (Option.map (fun n -> float_of_int n /. 0.4) evaluated) timings.prompt_per_second;
           if stream then (
             check (option (pair (option int) (option int))) (label ^ " usage delta")
               (Some (Some total, cached)) !delta;
             check (option (pair int (option bool))) (label ^ " prefill event")
               (Option.map (fun n -> n, Option.map (fun c -> c > 0) cached) evaluated) !prefill));
        Eio.Switch.fail sw Exit)
      with Exit -> ()) in
  List.iter (fun case -> exercise false case; exercise true case) cases
;;

let () =
  run
    "complete_http"
    [ ( "native pricing authority"
      , [ test_case "sync captures original rates" `Quick
            (test_native_http_pricing ~stream:false ~via_transport:false ~reported:true)
        ; test_case "sync omitted model remains unknown" `Quick
            (test_native_http_pricing ~stream:false ~via_transport:false ~reported:false)
        ; test_case "stream captures original rates" `Quick
            (test_native_http_pricing ~stream:true ~via_transport:false ~reported:true)
        ; test_case "stream omitted model remains unknown" `Quick
            (test_native_http_pricing ~stream:true ~via_transport:false ~reported:false)
        ; test_case "factory stream captures original rates" `Quick
            (test_native_http_pricing ~stream:true ~via_transport:true ~reported:true)
        ; test_case "factory stream omitted model remains unknown" `Quick
            (test_native_http_pricing ~stream:true ~via_transport:true ~reported:false) ] )
    ; ( "native_request_provenance"
      , [ test_case "success/error retain receipt without observer delivery"
            `Quick (test_native_completion_outcome ~via_transport:false)
        ; test_case "native transport factory preserves the received wire evidence"
            `Quick (test_native_completion_outcome ~via_transport:true)
        ; test_case "observation and provenance share the one digest of the sent body"
            `Quick test_request_digest_is_computed_once_for_observation_and_provenance
        ; test_case "public sync/stream outcomes preserve native success/error evidence"
            `Quick (test_native_completion_outcome ~public:true ~via_transport:false)
        ; test_case "public outcomes preserve factory success/error evidence"
            `Quick (test_native_completion_outcome ~public:true ~via_transport:true)
        ; test_case "custom callbacks explicitly leave native wire unobserved"
            `Quick test_custom_transport_outcome
        ; test_case "public custom and preflight states remain explicit"
            `Quick test_public_unobserved_and_preflight
        ; test_case "prepared evidence survives pre-dispatch rejection"
            `Quick test_prepared_rejection_retains_serialization
        ; test_case "wrong mode rejection preserves prepared evidence"
            `Quick test_prepared_wrong_mode_retains_serialization
        ; test_case "wrapped HTTP transport sends the admitted body"
            `Quick test_http_transport_sends_the_admitted_body
        ; test_case "work timeout preserves prepared evidence"
            `Quick test_prepared_work_timeout_retains_serialization
        ; test_case "failed serialization invents no receipt"
            `Quick test_native_completion_before_serialization ] )
    ; ( "Vertex native", [test_case "OAuth native sync and streaming tool response" `Quick test_vertex_native_transport; test_case "refresh failure blocks HTTP" `Quick test_refresh_failure_prevents_http] )
    ; ( "Responses tool image wire"
      , [ test_case "sync native tool images and history" `Quick
            (test_responses_tool_images_on_http ~stream:false)
        ; test_case "stream native tool images and history" `Quick
            (test_responses_tool_images_on_http ~stream:true) ] )
    ; ( "anthropic image wire"
      , [ test_case "sync history and tool image source carriers" `Quick
            (test_anthropic_image_sources_on_http ~stream:false)
        ; test_case "stream history and tool image source carriers" `Quick
            (test_anthropic_image_sources_on_http ~stream:true) ] )
    ; ( "complete"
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
        ; test_case "http error" `Quick test_complete_http_error
        ; test_case
            "wire observer sees exact sync body"
            `Quick
            test_complete_request_wire_observer_sees_exact_sync_body
        ; test_case
            "invalid URI rejects before wire observation"
            `Quick
            test_complete_invalid_uri_rejects_before_wire_observation
        ; test_case
            "stream body limit includes final wire injection"
            `Quick
            test_complete_stream_final_wire_injection_grows_the_body
        ; test_case
            "empty http error body has context"
            `Quick
            test_complete_http_empty_error_body_has_context
        ; test_case
            "glm spent usage window is a hard quota on both seams"
            `Quick
            test_glm_spent_usage_window_is_a_hard_quota_on_both_seams
        ; test_case
            "glm hard quota keeps the stated wait"
            `Quick
            test_glm_hard_quota_keeps_the_stated_wait
        ; test_case
            "glm window refusal is a context overflow on both seams"
            `Quick
            test_glm_window_refusal_is_a_context_overflow_on_both_seams
        ; test_case
            "glm throttle and unknown codes keep the status"
            `Quick
            test_glm_throttle_and_unknown_codes_keep_the_status
        ; test_case
            "an HTML error page is not kept on both seams"
            `Quick
            test_an_html_error_page_is_not_kept_on_both_seams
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
        ; test_case "non-retryable" `Quick test_complete_non_retryable
        ; test_case
            "body_timeout_s fires under server delay"
            `Quick
            test_complete_body_timeout_fires
        ; test_case
            "body_timeout_s no-op on fast response"
            `Quick
            test_complete_body_timeout_does_not_fire_on_fast_response
        ; test_case
            "sync uses only outer body timeout"
            `Quick
            test_complete_sync_uses_only_outer_body_timeout
        ; test_case
            "body_timeout_s without clock rejects before request"
            `Quick
            test_complete_body_timeout_without_clock_rejected_before_request
        ; test_case
            "body_timeout_s requires a finite positive value before request"
            `Quick
            test_complete_body_timeout_requires_finite_positive_value_before_request
        ; test_case
            "no body timeout and no clock stays unbounded"
            `Quick
            test_complete_without_body_timeout_or_clock_succeeds
        ; test_case
            "injected transport without body timeout stays unbounded"
            `Quick
            test_complete_injected_transport_without_timeout_is_unbounded
        ; test_case
            "injected transport rejects invalid deadlines before call"
            `Quick
            test_complete_injected_transport_rejects_invalid_deadlines_before_call
        ; test_case
            "injected transport accepts a positive body timeout"
            `Quick
            test_complete_injected_transport_positive_timeout_succeeds
        ; test_case
            "injected transport expiry is a typed body timeout"
            `Quick
            test_complete_injected_transport_timeout_is_typed
        ; test_case
            "injected transport inner timeout is not relabelled"
            `Quick
            test_complete_injected_transport_inner_timeout_is_not_relabelled
        ; test_case
            "deadline preflight precedes cache hit"
            `Quick
            test_complete_deadline_preflight_precedes_cache_hit
        ; test_case
            "unsupported reasoning rejects before sync or stream I/O"
            `Quick
            test_complete_rejects_unsupported_reasoning_before_io
        ; test_case
            "missing Anthropic output ceiling rejects before sync or stream I/O"
            `Quick
            test_complete_rejects_missing_anthropic_output_ceiling_before_io
        ] )
    ; "cache",
      [ test_case "store and hit" `Quick test_complete_cache_store_and_hit
      ; test_case "catalog defaults are part of the HTTP identity" `Quick
          test_response_cache_tracks_catalog_defaults
      ; test_case "shared admission keeps HTTP cache replay credential-scoped" `Quick
          test_shared_admission_keeps_http_cache_replay_credential_scoped
      ; test_case "reasoning source projects into HTTP cache identity" `Quick
          test_response_cache_tracks_reasoning_source_projection
      ; test_case "cached reasoning is not restamped" `Quick
          test_response_cache_does_not_restamp_cached_reasoning
      ; test_case "admitted body is reused and cache hits skip dispatch" `Quick
          test_response_cache_reuses_admitted_body_without_dispatch_on_hit
      ]
    ; ( "metrics"
      , [ test_case "callbacks" `Quick test_complete_metrics
        ; test_case "tool call callback" `Quick test_complete_tool_call_metrics
        ; test_case "error callback" `Quick test_complete_error_metrics
        ; test_case
            "direct streaming HTTP error uses metrics fallback"
            `Quick
            test_complete_stream_http_error_metrics_uses_fallback
        ; test_case
            "injected HTTP transport preserves streaming status"
            `Quick
            test_complete_injected_http_transport_preserves_stream_status_metrics
        ; test_case "direct sync status" `Quick (test_sync_observed_status ~injected:false)
        ; test_case "injected sync status" `Quick (test_sync_observed_status ~injected:true)
        ; test_case "direct status after permit release" `Quick
            (test_sync_status_after_admission ~injected:false)
        ; test_case "injected status after permit release" `Quick
            (test_sync_status_after_admission ~injected:true)
        ; test_case "stream permit budget begins with admission" `Quick
            test_stream_admission_starts_with_wait
        ; test_case "custom sync status" `Quick test_custom_transport_explicit_status
        ; test_case "global metric callbacks" `Quick test_metrics_global_callbacks
        ; test_case
            "global used when no per-call metrics"
            `Quick
            test_metrics_global_used_when_no_per_call_metrics
        ] )
    ; ( "stream"
      , [ test_case "sse ok" `Quick test_complete_stream_ok
        ; test_case
            "malformed SSE payload is a typed wire error"
            `Quick
            test_complete_stream_malformed_payload_is_wire_error
        ; test_case
            "provider error envelope is not a wire failure"
            `Quick
            test_complete_provider_error_envelope_is_not_a_wire_error
        ; test_case
            "a declared provider condition is that HttpError"
            `Quick
            test_complete_declared_provider_condition_is_that_http_error
        ; test_case
            "refused frames preserve optional diagnostics and terminal ordering"
            `Quick
            test_complete_stream_refused_frame_diagnostics
        ; test_case
            "malformed Ollama NDJSON preserves its wire format"
            `Quick
            test_complete_ollama_malformed_ndjson_is_wire_error
        ; test_case
            "Ollama provider errors are not wire failures"
            `Quick
            test_complete_ollama_provider_error_is_not_wire_error
        ; test_case
            "missing Ollama NDJSON fields are wire errors"
            `Quick
            test_complete_ollama_missing_required_ndjson_field_is_wire_error
        ; test_case
            "incomplete Ollama NDJSON preserves its wire format"
            `Quick
            test_complete_ollama_incomplete_ndjson_preserves_wire_format
        ; test_case
            "Kimi Anthropic Messages SSE codec"
            `Quick
            test_complete_kimi_anthropic_stream_codec
        ; test_case
            "wire observer sees exact stream body"
            `Quick
            test_complete_request_wire_observer_sees_exact_stream_body
        ; test_case
            "HTTP stream rejects typed empty completion"
            `Quick
            test_complete_stream_http_rejects_typed_empty_completion
        ; test_case "HTTP stream preserves content-free terminal" `Quick
            test_complete_stream_http_preserves_content_free_terminal
        ; test_case
            "preserves thinking signature"
            `Quick
            test_complete_stream_preserves_thinking_signature
        ; test_case
            "on_event exceptions are nonfatal"
            `Quick
            test_complete_stream_on_event_exception_is_nonfatal
        ; test_case
            "wire observer rejection is typed and nonfatal"
            `Quick
            test_complete_stream_wire_observer_rejection_is_typed_nonfatal
        ; test_case
            "wire failure telemetry exception is nonfatal"
            `Quick
            test_complete_stream_wire_failure_telemetry_exception_is_nonfatal
        ; test_case
            "transport on_event exceptions are nonfatal"
            `Quick
            test_complete_stream_transport_on_event_exception_is_nonfatal
        ; test_case
            "built-in stream preserves repeated incremental text"
            `Quick
            test_complete_stream_preserves_repeated_incremental_text
        ; test_case
            "built-in stream preserves repeated text and later output"
            `Quick
            test_complete_stream_preserves_repeated_text
        ; test_case
            "built-in stream preserves repeated reasoning and later output"
            `Quick
            test_complete_stream_preserves_repeated_reasoning
        ; test_case
            "built-in stream replaces invalid content with typed failure"
            `Quick
            test_complete_stream_replaces_invalid_content_with_typed_failure
        ; test_case
            "active chunks exceed idle total"
            `Quick
            test_complete_stream_active_chunks_can_exceed_idle_timeout_total
        ; test_case
            "stream idle timeout still fires"
            `Quick
            test_complete_stream_idle_timeout_still_fires
        ; test_case
            "an idle gap after output keeps the production state"
            `Quick
            test_complete_stream_idle_after_output_keeps_the_production_state
        ; test_case
            "a first-event timeout's telemetry is the first-token budget"
            `Quick
            test_complete_stream_first_event_timeout_telemetry_is_ttft
        ; test_case
            "Responses opening frame keeps the first-event budget"
            `Quick
            test_complete_stream_responses_prelude_keeps_first_event_budget
        ; test_case "gap summary matches the dispatched intervals" `Quick test_exact_gap_summary
        ; test_case "one gap beyond the sample limit" `Quick (test_sampled_gap_summary 1)
        ; test_case "long stream reports sampled gaps and exact peak" `Quick
            (test_sampled_gap_summary Telemetry_event.stream_gap_capacity)
        ; test_case "backwards gaps" `Quick (test_stream_clock_discontinuity `Backwards)
        ; test_case "gap recovery" `Quick (test_stream_clock_discontinuity `Recovery)
        ; test_case "first token with no clock" `Quick (test_stream_clock_discontinuity `Missing_first)
        ; test_case "Ollama stream model" `Quick test_ollama_stream_model
        ; test_case "chat stream model" `Quick test_chat_stream_model
        ; test_case "a pure timing frame cannot choose response identity" `Quick
            test_timing_only_frame_does_not_start_an_answer
        ; test_case "a repeated invalid total cannot erase a lifetime update" `Quick
            test_repeated_malformed_total
        ; test_case "conflicting stream model" `Quick test_conflicting_stream_model
        ; test_case "ambiguous chat model" `Quick test_ambiguous_chat_model
        ; test_case "empty choice model" `Quick test_empty_choice_model
        ; test_case "ambiguous Ollama model" `Quick test_ambiguous_ollama_model
        ; test_case "Responses terminal model" `Quick test_terminal_response_model
        ; test_case "sparse cache timing" `Quick test_sparse_timing_observations
        ; test_case "prefill explicit miss" `Quick test_prefill_explicit_miss
        ; test_case "sparse cache lifetimes" `Quick test_split_anthropic_lifetimes
        ; test_case "cumulative cache" `Quick test_cumulative_anthropic_cache
        ; test_case "new breakdown replaces older total" `Quick test_new_anthropic_lifetimes
        ; test_case "invalid cache lifetime on a sync response" `Quick test_cache_write_price_sync
        ; test_case "invalid cache lifetime on stream start" `Quick test_cache_write_price_start
        ; test_case "invalid cache lifetime on a later frame" `Quick test_cache_write_price_delta
        ; test_case "conflicting lifetimes keep spend unknown" `Quick test_contradictory_anthropic_lifetimes
        ; test_case "partial lifetime preserves total" `Quick test_partial_lifetime_preserves_total
        ; test_case "an allocated total cannot hide a rejected initial lifetime" `Quick test_full_bucket_in_start
        ; test_case "an allocated total cannot hide a rejected lifetime update" `Quick test_full_bucket_in_update
        ; test_case "a subtotal cannot validate a malformed snapshot" `Quick test_subtotal_before_invalid_snapshot
        ; test_case "invalid lifetime preserves subtotal" `Quick test_invalid_lifetime_preserves_subtotal
        ; test_case "both updated lifetimes replace flat count" `Quick test_fresh_lifetimes_after_flat_count
        ; test_case "invalid lifetime keeps the sibling update" `Quick test_malformed_lifetime_does_not_rollback_sibling
        ; test_case "a start alone distinguishes cache zero from absence"
            `Quick test_anthropic_start_only_cache_evidence
        ; test_case "a repeated Anthropic start cannot roll back newer usage"
            `Quick test_repeated_anthropic_prelude
        ; test_case "equal flat counters cannot hide different start evidence"
            `Quick test_prelude_conflicting_cache_evidence
        ; test_case "Chat duplicated terminal usage withdraws obsolete writes"
            `Quick test_chat_ambiguous_terminal_usage
        ; test_case "Responses rejects a malformed terminal reading" `Quick
            (test_responses_terminal_cache ~usage:{|"usage":false|} ~valid:false)
        ; test_case "Responses rejects a duplicated terminal reading" `Quick
            (test_responses_terminal_cache ~usage:{|"usage":null,"usage":{}|} ~valid:false)
        ; test_case "Responses preserves cache on a null terminal reading" `Quick
            (test_responses_terminal_cache ~usage:{|"usage":null|} ~valid:true)
        ; test_case "a corrected flat write replays without a rejection"
            `Quick test_corrected_anthropic_write
        ; test_case "rejected writes do not replay as reported zero"
            `Quick test_rejected_anthropic_write
        ; test_case "lifetimes replace invalid flat count" `Quick test_valid_lifetimes_after_invalid_flat
        ; test_case "a valid Chat total replaces a rejected total" `Quick test_chat_corrected_total
        ; test_case "Chat reconciles lifetimes independently" `Quick test_chat_partial_lifetime
        ; test_case "Responses retains initial lifetime evidence" `Quick test_responses_initial_lifetimes
        ; test_case "nullable cache writes agree with omission" `Quick test_nullable_cache_writes
        ; test_case "nullable Chat writes preserve preceding evidence" `Quick test_nullable_chat_write_stream
        ; test_case "nullable Anthropic writes preserve preceding evidence" `Quick test_nullable_anthropic_write_stream
        ; test_case "nullable Responses writes still price" `Quick test_nullable_response_writes
        ; test_case "invalid Chat write removes prior count" `Quick test_chat_invalidates_prior_cache_write
        ; test_case "invalid flat preserves derived writes" `Quick test_bad_flat_after_valid_lifetime
        ; test_case "sync cache observations" `Quick (test_chat_cache_observations false)
        ; test_case "stream cache observations" `Quick (test_chat_cache_observations true)
        ; test_case "split cache" `Quick test_split_chat_cache
        ; test_case "timing after DONE preserves completed Chat" `Quick test_timing_after_done
        ; test_case "real usage or content after DONE still fails" `Quick test_message_after_done
        ; test_case "last cache evidence reaches replay" `Quick test_last_cache_frame
        ; test_case "Anthropic cache observations" `Quick test_anthropic_cache_observations
        ; test_case "split Gemini token counters" `Quick test_split_gemini_usage
        ; test_case "Ollama terminal zero" `Quick test_replaced_ollama_usage
        ; test_case "Responses created usage" `Quick test_split_responses_usage
        ; test_case "reported token directions" `Quick (test_reported_token_directions false)
        ; test_case "reported streaming token directions" `Quick (test_reported_token_directions true)
        ; test_case "direct streaming metrics" `Quick (test_complete_stream_metrics `Direct)
        ; test_case "injected streaming metrics" `Quick (test_complete_stream_metrics `Injected)
        ; test_case "forwarded streaming metrics" `Quick (test_complete_stream_metrics `Forwarded)
        ; test_case
            "OpenAI-compat stream captures llama-server timings"
            `Quick
            test_complete_stream_openai_captures_llama_server_timings
        ; test_case
            "OpenAI-compat split-chunk stream backfills llama-server cache_n"
            `Quick
            test_complete_stream_openai_backfills_llama_timings_cache_n_on_split_chunks
        ; test_case
            "unknown stream latency stays unknown"
            `Quick
            test_complete_stream_unknown_latency_stays_unknown
        ; test_case
            "transport arm idle timeout (Agent Core contract)"
            `Quick
            test_complete_stream_transport_arm_idle_timeout
        ; test_case
            "long thinking is not cut off (bug #10 regression)"
            `Quick
            test_complete_stream_long_thinking_is_not_cut_off
        ; test_case
            "Anthropic omitted idle has no provider default"
            `Quick
            test_anthropic_omitted_idle_has_no_provider_default
        ; test_case
            "Ollama omitted idle has no provider default"
            `Quick
            test_ollama_omitted_idle_has_no_provider_default
        ; test_case
            "transport Anthropic omitted idle has no provider default"
            `Quick
            test_transport_anthropic_omitted_idle_has_no_provider_default
        ; test_case
            "clock-jump fixture fires explicit idle timeout"
            `Quick
            test_clock_jump_fixture_fires_explicit_idle_timeout
        ] )
    ; ( "Gemini usage total observation"
      , [ test_case "sync and stream carry the same verdict" `Quick
            test_gemini_total_token_mismatch_same_on_both_paths
        ; test_case "one response keeps the first disagreement" `Quick
            test_gemini_total_token_mismatch_keeps_the_first_verdict
        ; test_case
            "explicit cachedContents create/reuse/404-fallback + toolUsePromptTokenCount"
            `Quick
            test_gemini_explicit_cache_lifecycle_and_tool_use_prompt_tokens
        ; test_case
            "explicit cachedContents single auth resolve and bearer rotation stability"
            `Quick
            test_gemini_single_auth_resolve_and_bearer_rotation
        ; test_case
            "refreshable credential 401 invalidates and recovers once"
            `Quick
            test_gemini_401_invalidates_and_recovers_once
        ; test_case
            "stream non-cached 401 budget deduction, body_timeout_s knob label, and invalid \
             deadline preflight"
            `Quick
            test_stream_non_cached_401_budget_and_knob_labels
        ; test_case
            "explicit cachedContents single-flight coalescing and leader cancellation"
            `Quick
            test_gemini_context_cache_single_flight_and_cancellation
        ; test_case
            "explicit cachedContents negative 4xx cache vs transient retry"
            `Quick
            test_gemini_context_cache_negative_4xx_and_transient_retry
        ; test_case
            "explicit cachedContents timeout budget deduction (sync and stream)"
            `Quick
            test_gemini_explicit_cache_timeout_budget_deduction
        ; test_case
            "Ollama KV cache telemetry (sync and stream)"
            `Quick
            test_ollama_kv_cache_telemetry_sync_and_stream
        ] )
    ]
;;
