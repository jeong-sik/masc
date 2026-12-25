open Alcotest
open Llm_provider
open Test_complete_http_fixture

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
            | Http_error.NetworkError { message; _ }
            | Http_error.Connect_failed { message; _ }
            | Http_error.TimeoutError { message; _ } -> message
            | Http_error.HttpError { code; _ } -> Printf.sprintf "HTTP %d" code
            | Http_error.AcceptRejected { reason } -> reason
            | Http_error.ProviderTerminal { message; _ } -> message
            | Http_error.ProviderFailure { message; _ } -> message))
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
    | Error (Http_error.TimeoutError { phase; message }) ->
      check bool "the intended frame was read" true (Eio.Promise.is_resolved seen);
      check string "timeout phase" (Http_error.timeout_phase_to_label expected_phase)
        (Http_error.timeout_phase_to_label phase);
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
    ~expected_phase:(Http_error.Stream_idle Http_error.Streaming_answer)
    ~expected_timeout:(Telemetry_event.Stream_idle Http_error.Streaming_answer)
    ~check_message:(check string "idle budget and state"
      "stream_idle_timeout_s deadline exceeded while streaming_answer")
;;

let test_complete_stream_first_event_timeout_telemetry_is_ttft () =
  check_stream_stall ~frames:[ anthropic_sse_frame_message_start ]
    ~received:(function Types.MessageStart _ -> true | _ -> false)
    ~budget:(`First 0.08) ~expected_phase:Http_error.First_token
    ~expected_timeout:Telemetry_event.Ttft_exceeded ~check_message:ignore
;;

let test_complete_stream_idle_timeout_still_fires () =
  check_stream_stall ~frames:[]
    ~received:(function Types.Connected -> true | _ -> false)
    ~budget:(`Idle 0.03) ~expected_phase:Http_error.First_token
    ~expected_timeout:Telemetry_event.Ttft_exceeded
    ~check_message:(fun message ->
      check bool "idle budget" true
        (String.starts_with ~prefix:"stream_idle_timeout_s deadline exceeded" message))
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
    | Error (Http_error.TimeoutError { message; phase; _ }) ->
      fail
        (Printf.sprintf
           "the opening frame ended the first-event wait (phase %s): %s"
           (Http_error.timeout_phase_to_label phase)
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
            | Http_error.NetworkError { message; _ }
            | Http_error.Connect_failed { message; _ }
            | Http_error.TimeoutError { message; _ } -> message
            | Http_error.HttpError { code; _ } -> Printf.sprintf "HTTP %d" code
            | Http_error.AcceptRejected { reason } -> reason
            | Http_error.ProviderTerminal { message; _ } -> message
            | Http_error.ProviderFailure { message; _ } -> message))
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
    | Error (Http_error.TimeoutError { phase = Http_error.First_token; _ }) ->
      Eio.Switch.fail sw Exit
    | Ok _ -> fail "explicit idle timeout must fire across the clock jump"
    | Error _ -> fail "expected typed first-token timeout"
    | exception Eio.Time.Timeout -> fail "clock-jump fixture did not terminate"
  with
  | Exit -> ()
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
    | Error (Http_error.TimeoutError { phase = Http_error.First_token; _ }) ->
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
         (Http_error.TimeoutError { phase = Http_error.Non_streaming_body; message }) ->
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
       | Error (Http_error.TimeoutError { phase = Http_error.Non_streaming_body; _ })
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
     | Error (Http_error.AcceptRejected _) ->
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
         | Error (Http_error.AcceptRejected _) ->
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
   | Error (Http_error.AcceptRejected _) -> ()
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
       | Error (Http_error.AcceptRejected _) -> ()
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
  | Error (Http_error.TimeoutError { phase = Http_error.Non_streaming_body; message })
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
  | Error (Http_error.AcceptRejected _) ->
    check int "deadline preflight precedes cache lookup" 0 !cache_reads;
    check int "deadline preflight precedes dispatch observation" 0 !observations
  | Ok _ -> fail "cache hit silently bypassed invalid deadline contract"
  | Error _ -> fail "cache preflight returned the wrong typed error"
;;

let suites =
  [ ( "request deadlines"
    , [ test_case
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
      ] )
  ; ( "stream deadlines"
    , [ test_case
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
  ]
