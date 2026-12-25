open Alcotest
open Llm_provider
open Test_complete_http_fixture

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
              | Http_error.Sse ->
                  "text/event-stream", "data: " ^ raw ^ "\n\n", (fun url -> make_config url)
              | Http_error.Ndjson ->
                  "application/x-ndjson", raw ^ "\n",
                  make_config ~kind:Provider_config.Ollama ~request_path:"/api/chat" in
            let url = start_sse_server ~sw ~net:env#net ~content_type body in
            let failures = ref [] in
            let summaries = ref [] in
            let on_event = function
              | Types.SSEParseFailed { reason; raw } ->
                  failures := (Http_error.Sse, reason, raw, read_dump ()) :: !failures
              | Types.NDJSONParseFailed { reason; raw } ->
                  failures := (Http_error.Ndjson, reason, raw, read_dump ()) :: !failures
              | _ -> () in
            let on_telemetry = function
              | Telemetry_event.Streaming_summary { terminal; _ } ->
                  summaries := (terminal, read_dump ()) :: !summaries
              | _ -> () in
            let message = match
              (Complete.complete_stream ~sw ~net:env#net ~config:(config url)
                ~messages ~on_event ~on_telemetry ()).Llm_provider.Completion_outcome.result
            with
              | Error (Http_error.ProviderFailure
                  { kind = Http_error.Provider_wire_error
                      { format = actual; kind = Http_error.Malformed_payload }; message }) ->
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
            let label = Http_error.provider_wire_format_to_string format in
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
    [Http_error.Sse; Http_error.Ndjson]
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
         (Agent_core_sha256.hex body)
         observation.body_sha256
     | None, _ -> fail "SSE server did not capture the request body"
     | Some _, _ -> fail "stream request observer was not invoked exactly once");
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
         (Http_error.ProviderFailure
            { kind =
                Http_error.Provider_wire_error
                  { format = Http_error.Sse; kind = Http_error.Malformed_payload }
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
         (Http_error.ProviderFailure
            { kind = Http_error.Provider_reported_error { error_type = Some _ }; _ }) ->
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
         (Http_error.HttpError
            { code = 502; body = Http_error.Received body; retry_after_header = None }) ->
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
         (Http_error.ProviderFailure
            { kind =
                Http_error.Provider_wire_error
                  { format = Http_error.Ndjson; kind = Http_error.Malformed_payload }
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
         (Http_error.ProviderFailure
            { kind = Http_error.Provider_reported_error { error_type = None }; _ }) -> ()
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
         (Http_error.ProviderFailure
            { kind =
                Http_error.Provider_wire_error
                  { format = Http_error.Ndjson; kind = Http_error.Malformed_payload }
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
         (Http_error.ProviderFailure
            { kind =
                Http_error.Provider_wire_error
                  { format = Http_error.Ndjson; kind = Http_error.Incomplete_stream }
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

let suites =
  [ ( "stream wire"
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
      ] )
  ]
