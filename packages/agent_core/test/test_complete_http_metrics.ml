open Alcotest
open Llm_provider
open Test_complete_http_fixture

let ollama_tool_call_response () =
  {|{"model":"qwen3:8b","done":true,"done_reason":"tool_calls",
     "message":{"role":"assistant","content":"",
       "tool_calls":[
         {"function":{"index":0,"name":"get_temperature","arguments":{"city":"New York"}}},
         {"function":{"index":1,"name":"get_conditions","arguments":{"city":"London"}}}
       ]}}|}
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
     | Error (Http_error.HttpError { code = 400; _ }) -> ()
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

let suites =
  [ ( "metrics"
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
  ]
