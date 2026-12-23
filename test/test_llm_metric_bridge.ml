module Bridge = Masc.Llm_metric_bridge
module Metrics = Masc.Otel_metric_store

let metric name ~labels =
  Metrics.metric_value_or_zero name ~labels ()

let check_metric_delta label name ~labels ~before ~delta =
  Alcotest.(check (float 0.0001))
    label
    (before +. delta)
    (metric name ~labels)

let same_labels expected actual =
  List.sort compare expected = List.sort compare actual
;;

let find_otel_sample name ~labels =
  Metrics.otel_samples_for_test ()
  |> List.find_opt (fun (sample : Otel_metrics.sample) ->
    String.equal sample.name name && same_labels labels sample.labels)
;;

let test_metric_names_stable () =
  Alcotest.(check string)
    "cache hits metric"
    "masc_llm_provider_cache_hits_total"
    Metrics.metric_llm_provider_cache_hits;
  Alcotest.(check string)
    "cache misses metric"
    "masc_llm_provider_cache_misses_total"
    Metrics.metric_llm_provider_cache_misses;
  Alcotest.(check string)
    "requests started metric"
    "masc_llm_provider_requests_started_total"
    Metrics.metric_llm_provider_requests_started;
  Alcotest.(check string)
    "errors metric"
    "masc_llm_provider_errors_total"
    Metrics.metric_llm_provider_errors;
  Alcotest.(check string)
    "errors by reason metric"
    "masc_llm_provider_errors_by_reason_total"
    Metrics.metric_llm_provider_errors_by_reason;
  Alcotest.(check string)
    "retries metric"
    "masc_llm_provider_retries_total"
    Metrics.metric_llm_provider_retries;
  Alcotest.(check string)
    "input tokens metric"
    "masc_llm_provider_input_tokens_total"
    Metrics.metric_llm_provider_input_tokens;
  Alcotest.(check string)
    "output tokens metric"
    "masc_llm_provider_output_tokens_total"
    Metrics.metric_llm_provider_output_tokens;
  Alcotest.(check string)
    "tool calls metric"
    "masc_llm_provider_tool_calls_total"
    Metrics.metric_llm_provider_tool_calls;
  Alcotest.(check string)
    "request latency clamped metric"
    "masc_llm_provider_request_latency_clamped_total"
    Metrics.metric_llm_provider_request_latency_clamped;
  Alcotest.(check string)
    "streaming first chunk metric"
    "masc_llm_provider_streaming_first_chunk_seconds"
    Metrics.metric_llm_provider_streaming_first_chunk;
  Alcotest.(check string)
    "streaming inter chunk metric"
    "masc_llm_provider_streaming_inter_chunk_seconds"
    Metrics.metric_llm_provider_streaming_inter_chunk

let test_metric_store_exports_otel_samples () =
  let model_id = Printf.sprintf "bridge-otel-sample-%d" (Unix.getpid ()) in
  let labels = [ ("model", model_id) ] in
  let before = metric Metrics.metric_llm_provider_cache_hits ~labels in
  Bridge.emit_cache_hit ~model_id;
  match find_otel_sample Metrics.metric_llm_provider_cache_hits ~labels with
  | None -> Alcotest.fail "missing cache hit metric in OTel sample snapshot"
  | Some sample ->
    Alcotest.(check (float 0.0001))
      "sample value reflects metric store"
      (before +. 1.0)
      sample.value;
    (match sample.kind with
     | Otel_metrics.Counter -> ()
     | _ -> Alcotest.fail "cache hit metric must export as OTel counter")

let test_metric_store_registers_otel_source_once () =
  Alcotest.(check bool)
    "source starts unregistered in this test process"
    false
    (Metrics.otel_source_registered_for_test ());
  Metrics.register_otel_source_once ();
  Alcotest.(check bool)
    "source is marked registered"
    true
    (Metrics.otel_source_registered_for_test ());
  Metrics.register_otel_source_once ();
  Alcotest.(check bool)
    "second registration stays registered"
    true
    (Metrics.otel_source_registered_for_test ())

let test_sink_records_agent_core_callbacks () =
  let sink : Llm_provider.Metrics.t = Bridge.make_sink () in
  let model_id = Printf.sprintf "bridge-test-model-%d" (Unix.getpid ()) in
  let provider = "bridge-test-provider" in
  let model_labels = [ ("model", model_id) ] in
  let provider_model_labels = [ ("provider", provider); ("model", model_id) ] in
  let retry_labels =
    [ ("provider", provider); ("model", model_id); ("attempt", "2") ]
  in
  let before_hit = metric Metrics.metric_llm_provider_cache_hits ~labels:model_labels in
  let before_miss = metric Metrics.metric_llm_provider_cache_misses ~labels:model_labels in
  let before_start =
    metric Metrics.metric_llm_provider_requests_started ~labels:provider_model_labels
  in
  let before_error = metric Metrics.metric_llm_provider_errors ~labels:provider_model_labels in
  let error_reason_labels =
    provider_model_labels @ [ "error_reason", "unknown" ]
  in
  let before_error_reason =
    metric Metrics.metric_llm_provider_errors_by_reason ~labels:error_reason_labels
  in
  let before_retry = metric Metrics.metric_llm_provider_retries ~labels:retry_labels in
  let before_input =
    metric Metrics.metric_llm_provider_input_tokens ~labels:provider_model_labels
  in
  let before_output =
    metric Metrics.metric_llm_provider_output_tokens ~labels:provider_model_labels
  in
  let before_tool_calls =
    metric Metrics.metric_llm_provider_tool_calls ~labels:provider_model_labels
  in
  let before_stream_first =
    metric
      (Metrics.metric_llm_provider_streaming_first_chunk ^ "_count")
      ~labels:provider_model_labels
  in
  let before_stream_inter =
    metric
      (Metrics.metric_llm_provider_streaming_inter_chunk ^ "_count")
      ~labels:provider_model_labels
  in
  sink.on_cache_hit ~model_id;
  sink.on_cache_miss ~model_id;
  sink.on_request_start ~provider ~model_id;
  sink.on_error
    ~provider ~model_id
    ~message:"ignored-freeform-error"
    ~reason:Llm_provider.Metrics.Unknown;
  sink.on_retry ~provider ~model_id ~attempt:2;
  Llm_provider.Metrics.report_token_usage sink
    ~provider ~model_id ~input_tokens:(Some 17) ~output_tokens:(Some 23);
  sink.on_tool_calls ~provider ~model_id ~count:3;
  sink.on_streaming_first_chunk ~provider ~model_id ~ttfrc_ms:25.0;
  sink.on_streaming_chunk ~provider ~model_id ~chunk_index:1 ~inter_chunk_ms:7.5;
  check_metric_delta "cache hit +1"
    Metrics.metric_llm_provider_cache_hits
    ~labels:model_labels ~before:before_hit ~delta:1.0;
  check_metric_delta "cache miss +1"
    Metrics.metric_llm_provider_cache_misses
    ~labels:model_labels ~before:before_miss ~delta:1.0;
  check_metric_delta "request start +1"
    Metrics.metric_llm_provider_requests_started
    ~labels:provider_model_labels ~before:before_start ~delta:1.0;
  check_metric_delta "error +1"
    Metrics.metric_llm_provider_errors
    ~labels:provider_model_labels ~before:before_error ~delta:1.0;
  check_metric_delta "error reason +1"
    Metrics.metric_llm_provider_errors_by_reason
    ~labels:error_reason_labels ~before:before_error_reason ~delta:1.0;
  check_metric_delta "retry +1"
    Metrics.metric_llm_provider_retries
    ~labels:retry_labels ~before:before_retry ~delta:1.0;
  check_metric_delta "input tokens +17"
    Metrics.metric_llm_provider_input_tokens
    ~labels:provider_model_labels ~before:before_input ~delta:17.0;
  check_metric_delta "output tokens +23"
    Metrics.metric_llm_provider_output_tokens
    ~labels:provider_model_labels ~before:before_output ~delta:23.0;
  check_metric_delta "tool calls +3"
    Metrics.metric_llm_provider_tool_calls
    ~labels:provider_model_labels ~before:before_tool_calls ~delta:3.0;
  check_metric_delta "streaming first chunk count +1"
    (Metrics.metric_llm_provider_streaming_first_chunk ^ "_count")
    ~labels:provider_model_labels ~before:before_stream_first ~delta:1.0;
  check_metric_delta "streaming inter chunk count +1"
    (Metrics.metric_llm_provider_streaming_inter_chunk ^ "_count")
    ~labels:provider_model_labels ~before:before_stream_inter ~delta:1.0

let test_streaming_metrics_ignore_invalid_ms () =
  let model_id =
    Printf.sprintf "bridge-streaming-invalid-%d" (Unix.getpid ())
  in
  let provider = "bridge-streaming-provider" in
  let labels = [ ("provider", provider); ("model", model_id) ] in
  let first_before =
    metric (Metrics.metric_llm_provider_streaming_first_chunk ^ "_count") ~labels
  in
  let inter_before =
    metric (Metrics.metric_llm_provider_streaming_inter_chunk ^ "_count") ~labels
  in
  Bridge.emit_streaming_first_chunk ~provider ~model_id ~ttfrc_ms:(-0.5);
  Bridge.emit_streaming_chunk
    ~provider ~model_id ~chunk_index:1 ~inter_chunk_ms:(0.0 /. 0.0);
  check_metric_delta "invalid first chunk ignored"
    (Metrics.metric_llm_provider_streaming_first_chunk ^ "_count")
    ~labels ~before:first_before ~delta:0.0;
  check_metric_delta "invalid inter chunk ignored"
    (Metrics.metric_llm_provider_streaming_inter_chunk ^ "_count")
    ~labels ~before:inter_before ~delta:0.0

let test_streaming_invalid_ms_increments_typed_counter () =
  let model_id =
    Printf.sprintf "bridge-streaming-typed-%d" (Unix.getpid ())
  in
  let provider = "bridge-streaming-typed-provider" in
  let first_negative =
    [ ("provider", provider); ("model", model_id); ("reason", "negative") ]
  in
  let inter_not_finite =
    [ ("provider", provider); ("model", model_id); ("reason", "not_finite") ]
  in
  let before_first =
    metric Metrics.metric_llm_provider_streaming_first_chunk_invalid
      ~labels:first_negative
  in
  let before_inter =
    metric Metrics.metric_llm_provider_streaming_inter_chunk_invalid
      ~labels:inter_not_finite
  in
  Bridge.emit_streaming_first_chunk ~provider ~model_id ~ttfrc_ms:(-0.5);
  Bridge.emit_streaming_chunk
    ~provider ~model_id ~chunk_index:1 ~inter_chunk_ms:(0.0 /. 0.0);
  check_metric_delta "streaming first chunk negative +1"
    Metrics.metric_llm_provider_streaming_first_chunk_invalid
    ~labels:first_negative ~before:before_first ~delta:1.0;
  check_metric_delta "streaming inter chunk not_finite +1"
    Metrics.metric_llm_provider_streaming_inter_chunk_invalid
    ~labels:inter_not_finite ~before:before_inter ~delta:1.0

let test_streaming_invalid_ms_distinguishes_not_finite_from_negative () =
  let model_id =
    Printf.sprintf "bridge-streaming-distinct-%d" (Unix.getpid ())
  in
  let provider = "bridge-streaming-distinct-provider" in
  let first_not_finite =
    [ ("provider", provider); ("model", model_id); ("reason", "not_finite") ]
  in
  let first_negative =
    [ ("provider", provider); ("model", model_id); ("reason", "negative") ]
  in
  let before_nf =
    metric Metrics.metric_llm_provider_streaming_first_chunk_invalid
      ~labels:first_not_finite
  in
  let before_negative =
    metric Metrics.metric_llm_provider_streaming_first_chunk_invalid
      ~labels:first_negative
  in
  Bridge.emit_streaming_first_chunk
    ~provider ~model_id ~ttfrc_ms:Float.infinity;
  Bridge.emit_streaming_first_chunk
    ~provider ~model_id ~ttfrc_ms:(-1.0);
  check_metric_delta "infinity routes to not_finite reason"
    Metrics.metric_llm_provider_streaming_first_chunk_invalid
    ~labels:first_not_finite ~before:before_nf ~delta:1.0;
  check_metric_delta "negative routes to negative reason"
    Metrics.metric_llm_provider_streaming_first_chunk_invalid
    ~labels:first_negative ~before:before_negative ~delta:1.0

let test_sink_reports_an_invalid_interval_and_measures_the_rest () =
  let provider = "stream" and model_id = "clock-jump" in
  let labels = [ "provider", provider; "model", model_id ] in
  let invalid = Metrics.metric_llm_provider_streaming_inter_chunk_invalid in
  let duration = Metrics.metric_llm_provider_streaming_inter_chunk in
  let negative = labels @ [ "reason", "negative" ] in
  let bad = metric invalid ~labels:negative in
  let count = metric (duration ^ "_count") ~labels in
  let before = metric duration ~labels in
  let sink = Bridge.make_sink () in
  sink.on_streaming_chunk ~provider ~model_id ~chunk_index:1 ~inter_chunk_ms:(-1000.);
  sink.on_streaming_chunk ~provider ~model_id ~chunk_index:2 ~inter_chunk_ms:500.;
  check_metric_delta "one diagnostic" invalid ~labels:negative ~before:bad ~delta:1.;
  check_metric_delta "measured count" (duration ^ "_count") ~labels ~before:count ~delta:1.;
  check_metric_delta "measured seconds" duration ~labels ~before ~delta:0.5

let test_request_latency_missing_provider_counter () =
  let model_id =
    Printf.sprintf "bridge-latency-provider-missing-%d" (Unix.getpid ())
  in
  let clamp_labels =
    [ ("provider", "unknown")
    ; ("model", model_id)
    ; ("reason", "provider_missing")
    ]
  in
  let before =
    metric Metrics.metric_llm_provider_request_latency_clamped
      ~labels:clamp_labels
  in
  Bridge.emit_request_latency ~model_id ~latency_ms:42 ();
  check_metric_delta "missing provider increments clamp counter"
    Metrics.metric_llm_provider_request_latency_clamped
    ~labels:clamp_labels ~before ~delta:1.0

let test_request_latency_no_model_id_clamped_counter () =
  let clamp_labels =
    [ ("provider", "unknown")
    ; ("model", "")
    ; ("reason", "provider_unknown_no_model_id")
    ]
  in
  let before =
    metric Metrics.metric_llm_provider_request_latency_clamped
      ~labels:clamp_labels
  in
  Bridge.emit_request_latency ~model_id:"" ~latency_ms:42 ();
  check_metric_delta "empty model_id increments distinct clamp reason"
    Metrics.metric_llm_provider_request_latency_clamped
    ~labels:clamp_labels ~before ~delta:1.0

let assoc_string key attrs =
  match List.assoc_opt key attrs with
  | Some (`String value) -> value
  | Some _ -> Alcotest.failf "expected string attr %s" key
  | None -> Alcotest.failf "missing attr %s" key

let assoc_float key attrs =
  match List.assoc_opt key attrs with
  | Some (`Float value) -> value
  | Some _ -> Alcotest.failf "expected float attr %s" key
  | None -> Alcotest.failf "missing attr %s" key

let assoc_int key attrs =
  match List.assoc_opt key attrs with
  | Some (`Int value) -> value
  | Some _ -> Alcotest.failf "expected int attr %s" key
  | None -> Alcotest.failf "missing attr %s" key

let assoc_bool key attrs =
  match List.assoc_opt key attrs with
  | Some (`Bool value) -> value
  | Some _ -> Alcotest.failf "expected bool attr %s" key
  | None -> Alcotest.failf "missing attr %s" key

let genai_base_labels ~provider ~model_id =
  [ (Otel_genai.Attr_key.gen_ai_operation_name, "chat")
  ; (Otel_genai.Attr_key.gen_ai_provider_name, provider)
  ; (Otel_genai.Attr_key.gen_ai_request_model, model_id)
  ]

let genai_token_labels ~provider ~model_id ~token_type =
  genai_base_labels ~provider ~model_id
  @ [ (Otel_genai.Attr_key.gen_ai_token_type, token_type) ]

let test_multiple_operations_one_span () =
  let module Key = Otel_genai.Attr_key in
  let span = ref [] and events = ref [] in
  let sink = Bridge.make_sink () in
  let report ?response_model model_id stream =
    Llm_provider.Metrics.report_token_usage ?response_model ~request_stream:stream sink
      ~provider:"provider" ~model_id ~input_tokens:(Some 0) ~output_tokens:None
  in
  Otel_spans.with_test_event_emitter ~enabled:true
    ~emit_attrs:(fun ~attrs -> span := attrs @ !span)
    ~emit_event:(fun ~name ~attrs ->
      if String.equal name Otel_genai.Event_name.client_inference_operation_details
      then events := attrs :: !events)
    (fun () ->
       Bridge.emit_streaming_first_chunk ~provider:"provider" ~model_id:"first" ~ttfrc_ms:0.5;
       report "first" true ~response_model:"first-release";
       report "second" false;
       Bridge.emit_keeper_turn_details ~finish_reason:"end_turn" ());
  (match !events with
   | [second; first] ->
     Alcotest.(check string) "reported only for first" "first-release"
       (assoc_string Key.gen_ai_response_model first);
     Alcotest.(check string) "second request" "second" (assoc_string Key.gen_ai_request_model second);
     Alcotest.(check bool) "no inherited model" false (List.mem_assoc Key.gen_ai_response_model second);
     Alcotest.(check bool) "second mode" false (assoc_bool Key.gen_ai_request_stream second)
   | _ -> Alcotest.fail "expected two provider observations");
  Alcotest.(check bool) "no per-request attributes left on the shared span" true (!span = [])
;;

let test_completion_usage_provenance () =
  let open Llm_provider in
  let module Key = Otel_genai.Attr_key in
  let provider = Provider_config.OpenAI_compat in
  let requested = "requested-alias" in
  let config =
    Provider_config.make ~kind:provider ~model_id:requested
      ~base_url:"http://localhost" ~request_path:"/v1/chat/completions" ()
  in
  let inner = Bridge.make_sink () in
  let readings = ref [] in
  let metrics =
    { inner with
      Metrics.on_token_usage =
        (fun (usage : Metrics.token_usage) ->
          readings := usage :: !readings;
          inner.Metrics.on_token_usage usage)
    }
  in
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let check ~stream reported expected =
    let telemetry =
      { Types.default_inference_telemetry with reported_model = Some reported }
    in
    let response : Types.api_response =
      { id = "response"; model = "display-only"; stop_reason = Types.EndTurn
      ; content = [Types.Text "ok"]; unreadable_tool_uses = []
      ; usage = Some { input_tokens = 0; output_tokens = 4; cache_creation_input_tokens = 0
                     ; cache_read_input_tokens = 0; cost_usd = None }
      ; telemetry = Some telemetry }
    in
    let transport = Llm_transport.custom
        { complete_sync = (fun _ -> { response = Ok response; latency_ms = Some 3 })
        ; complete_stream = (fun ?on_telemetry:_ ~on_event:_ _ -> Ok response) }
    in
    let span = ref [] and events = ref [] in
    let messages = [Types.user_msg "usage"] in
    let result =
      Otel_spans.with_test_event_emitter ~enabled:true
        ~emit_attrs:(fun ~attrs -> span := attrs @ !span)
        ~emit_event:(fun ~name ~attrs ->
          if String.equal name Otel_genai.Event_name.client_inference_operation_details
          then events := attrs :: !events)
        (fun () ->
          if stream then
            Complete.complete_stream ~sw ~net:env#net ~transport ~config ~messages
              ~on_event:ignore ~metrics ()
          else Complete.complete ~sw ~net:env#net ~transport ~config ~messages ~metrics ())
    in
    Alcotest.(check bool) "completed" true (Result.is_ok result.Completion_outcome.result);
    let check_attrs attrs =
      Alcotest.(check string) "request remains the alias" requested (assoc_string Key.gen_ai_request_model attrs);
      Alcotest.(check (option string)) "provider-reported model" expected
        (if List.mem_assoc Key.gen_ai_response_model attrs then
           Some (assoc_string Key.gen_ai_response_model attrs)
         else None);
      Alcotest.(check bool) "request mode" stream (assoc_bool Key.gen_ai_request_stream attrs);
      Alcotest.(check int) "measured zero" 0 (assoc_int Key.gen_ai_usage_input_tokens attrs)
    in
    Alcotest.(check bool) "no request attrs on the agent run" true (!span = []);
    match !events with
    | [attrs] -> check_attrs attrs
    | _ -> Alcotest.fail "expected one usage event per request"
  in
  check ~stream:false (Types.Provider_reported_model "actual-release") (Some "actual-release");
  check ~stream:true Types.Provider_model_not_reported None;
  check ~stream:true (Types.Provider_reported_model "   ") None;
  check ~stream:true (Types.Provider_reported_model "second-release") (Some "second-release");
  Alcotest.(check (list (pair string (option int))))
    "every reading names the requested model"
    (List.init 4 (fun _ -> requested, Some 4))
    (List.map
       (fun (usage : Metrics.token_usage) -> usage.model_id, usage.output_tokens)
       !readings)
;;

let report_tokens ~provider ~model_id ~input_tokens ~output_tokens =
  (Bridge.make_sink ()).on_token_usage
    { provider
    ; model_id
    ; response_model = None
    ; request_stream = None
    ; input_tokens = Some input_tokens
    ; output_tokens = Some output_tokens
    }
;;

let test_usage_evidence () =
  let module Key = Otel_genai.Attr_key in
  let provider = "evidence" and model_id = "requested" in
  let count token_type =
    metric (Otel_genai.Metric_name.client_token_usage ^ "_count")
      ~labels:(genai_token_labels ~provider ~model_id ~token_type)
  in
  let input_before = count "input" and output_before = count "output" in
  let span = ref [] and events = ref [] in
  Otel_spans.with_test_event_emitter ~enabled:true
    ~emit_attrs:(fun ~attrs -> span := attrs @ !span)
    ~emit_event:(fun ~name:_ ~attrs -> events := attrs :: !events)
    (fun () ->
       report_tokens ~provider ~model_id ~input_tokens:(-1) ~output_tokens:0;
       Bridge.emit_usage_details ~provider ~model_id ~cache_read_input_tokens:0
         ~cache_creation_input_tokens:(-2) ~reasoning_output_tokens:0 ~request_stream:false ();
       Bridge.emit_usage_details ~provider ~model_id ~input_tokens:(-3) ());
  Alcotest.(check (pair (float 0.) (float 0.))) "only valid directions reach histograms"
    (input_before, output_before +. 1.) (count "input", count "output");
  let verify attrs =
    List.iter (fun key ->
      Alcotest.(check bool) key false (List.mem_assoc key attrs))
      [ Key.gen_ai_response_model; Key.gen_ai_usage_input_tokens
      ; Key.gen_ai_usage_cache_creation_input_tokens ];
    List.iter (fun key -> Alcotest.(check int) key 0 (assoc_int key attrs))
      [ Key.gen_ai_usage_output_tokens; Key.gen_ai_usage_reasoning_output_tokens
      ; Key.gen_ai_usage_cache_read_input_tokens ];
    Alcotest.(check bool) "explicit non-stream" false (assoc_bool Key.gen_ai_request_stream attrs)
  in
  Alcotest.(check bool) "no merged counters on the agent run" true (!span = []);
  match !events with
  | [ details; usage ] -> verify (details @ usage)
  | _ -> Alcotest.fail "expected the zero-usage event and the explicit details"
;;

let test_token_usage_emits_genai_otel_surface () =
  let events = ref [] in
  let span_attrs = ref [] in
  let provider = "bridge-genai-provider" in
  let model_id = Printf.sprintf "bridge-genai-token-%d" (Unix.getpid ()) in
  let input_labels = genai_token_labels ~provider ~model_id ~token_type:"input" in
  let output_labels = genai_token_labels ~provider ~model_id ~token_type:"output" in
  let before_input =
    metric Otel_genai.Metric_name.client_token_usage ~labels:input_labels
  in
  let before_output =
    metric Otel_genai.Metric_name.client_token_usage ~labels:output_labels
  in
  Otel_spans.with_test_event_emitter ~enabled:true
    ~emit_event:(fun ~name ~attrs -> events := (name, attrs) :: !events)
    ~emit_attrs:(fun ~attrs -> span_attrs := attrs @ !span_attrs)
    (fun () ->
       report_tokens
         ~provider
         ~model_id
         ~input_tokens:17
         ~output_tokens:23);
  check_metric_delta "genai input token usage +17"
    Otel_genai.Metric_name.client_token_usage
    ~labels:input_labels
    ~before:before_input
    ~delta:17.0;
  check_metric_delta "genai output token usage +23"
    Otel_genai.Metric_name.client_token_usage
    ~labels:output_labels
    ~before:before_output
    ~delta:23.0;
  (match find_otel_sample Otel_genai.Metric_name.client_token_usage ~labels:input_labels with
   | Some { kind = Otel_metrics.Histogram; _ } -> ()
   | Some _ -> Alcotest.fail "genai token usage must export as OTel histogram"
   | None -> Alcotest.fail "missing genai token usage sample");
  Alcotest.(check bool) "no singular token attrs on the run" true (!span_attrs = []);
  (match List.rev !events with
   | [ name, attrs ] ->
     Alcotest.(check string)
       "operation details event"
       Otel_genai.Event_name.client_inference_operation_details
       name;
     Alcotest.(check string) "event provider" provider
       (assoc_string Otel_genai.Attr_key.gen_ai_provider_name attrs);
     Alcotest.(check int) "event output tokens" 23
       (assoc_int Otel_genai.Attr_key.gen_ai_usage_output_tokens attrs);
     Alcotest.(check int)
       "event input tokens"
       17
       (assoc_int Otel_genai.Attr_key.gen_ai_usage_input_tokens attrs)
   | other ->
     Alcotest.failf "expected one token usage OTel event, got %d"
       (List.length other))

let test_usage_details_emit_cache_reasoning_attrs_without_token_type_aliases () =
  let events = ref [] in
  let span_attrs = ref [] in
  let provider = "bridge-genai-detail-provider" in
  let model_id = Printf.sprintf "bridge-genai-detail-%d" (Unix.getpid ()) in
  let cache_read_labels =
    genai_token_labels ~provider ~model_id ~token_type:"cache_read"
  in
  let reasoning_labels =
    genai_token_labels ~provider ~model_id ~token_type:"reasoning"
  in
  let before_cache_read =
    metric Otel_genai.Metric_name.client_token_usage ~labels:cache_read_labels
  in
  let before_reasoning =
    metric Otel_genai.Metric_name.client_token_usage ~labels:reasoning_labels
  in
  Otel_spans.with_test_event_emitter ~enabled:true
    ~emit_event:(fun ~name ~attrs -> events := (name, attrs) :: !events)
    ~emit_attrs:(fun ~attrs -> span_attrs := attrs @ !span_attrs)
    (fun () ->
       Bridge.emit_usage_details
         ~provider
         ~model_id
         ~cache_creation_input_tokens:5
         ~cache_read_input_tokens:7
         ~reasoning_output_tokens:11
         ());
  check_metric_delta "cache_read is not a gen_ai.token.type alias"
    Otel_genai.Metric_name.client_token_usage
    ~labels:cache_read_labels
    ~before:before_cache_read
    ~delta:0.0;
  check_metric_delta "reasoning is not a gen_ai.token.type alias"
    Otel_genai.Metric_name.client_token_usage
    ~labels:reasoning_labels
    ~before:before_reasoning
    ~delta:0.0;
  Alcotest.(check bool) "no merged cache attributes" true (!span_attrs = []);
  (match List.rev !events with
   | [ name, attrs ] ->
     Alcotest.(check string)
       "operation details event"
       Otel_genai.Event_name.client_inference_operation_details
       name;
     Alcotest.(check int) "event cache creation tokens" 5
       (assoc_int Otel_genai.Attr_key.gen_ai_usage_cache_creation_input_tokens attrs);
     Alcotest.(check int) "event reasoning tokens" 11
       (assoc_int Otel_genai.Attr_key.gen_ai_usage_reasoning_output_tokens attrs);
     Alcotest.(check int)
       "event cache read tokens"
       7
       (assoc_int Otel_genai.Attr_key.gen_ai_usage_cache_read_input_tokens attrs)
  | other ->
     Alcotest.failf "expected one GenAI usage-details event, got %d"
       (List.length other))

let test_usage_details_emit_masc_finish_reason_extension () =
  let events = ref [] in
  let span_attrs = ref [] in
  let provider = "bridge-genai-finish-provider" in
  let model_id = Printf.sprintf "bridge-genai-finish-%d" (Unix.getpid ()) in
  Otel_spans.with_test_event_emitter ~enabled:true
    ~emit_event:(fun ~name ~attrs -> events := (name, attrs) :: !events)
    ~emit_attrs:(fun ~attrs -> span_attrs := attrs @ !span_attrs)
    (fun () ->
       Bridge.emit_usage_details
         ~provider
         ~model_id
         ~request_stream:true
         ~finish_reason:"end_turn"
         ());
  Alcotest.(check bool) "no last-writer finish reason" true (!span_attrs = []);
  (match List.rev !events with
   | [ name, attrs ] ->
     Alcotest.(check string)
       "operation details event"
       Otel_genai.Event_name.client_inference_operation_details
       name;
     Alcotest.(check bool) "official finish_reasons is not string-encoded" false
       (List.mem_assoc "gen_ai.response.finish_reasons" attrs);
     Alcotest.(check string)
       "event finish reason extension"
       "end_turn"
       (assoc_string
          Otel_genai.Attr_key.masc_gen_ai_response_finish_reason
          attrs);
     Alcotest.(check bool)
       "event request stream"
       true
       (assoc_bool Otel_genai.Attr_key.gen_ai_request_stream attrs)
   | other ->
     Alcotest.failf "expected one GenAI finish-reason event, got %d"
       (List.length other))

let test_latency_and_streaming_emit_genai_metrics () =
  let provider = "bridge-genai-latency-provider" in
  let model_id = Printf.sprintf "bridge-genai-latency-%d" (Unix.getpid ()) in
  let labels = genai_base_labels ~provider ~model_id in
  let before_duration =
    metric Otel_genai.Metric_name.client_operation_duration ~labels
  in
  let before_ttf =
    metric Otel_genai.Metric_name.client_operation_time_to_first_chunk ~labels
  in
  let before_chunk =
    metric Otel_genai.Metric_name.client_operation_time_per_output_chunk ~labels
  in
  Bridge.emit_request_latency ~provider ~model_id ~latency_ms:125 ();
  Bridge.emit_streaming_first_chunk ~provider ~model_id ~ttfrc_ms:25.0;
  Bridge.emit_streaming_chunk
    ~provider
    ~model_id
    ~chunk_index:3
    ~inter_chunk_ms:7.5;
  check_metric_delta "genai operation duration +0.125s"
    Otel_genai.Metric_name.client_operation_duration
    ~labels
    ~before:before_duration
    ~delta:0.125;
  check_metric_delta "genai time to first chunk +0.025s"
    Otel_genai.Metric_name.client_operation_time_to_first_chunk
    ~labels
    ~before:before_ttf
    ~delta:0.025;
  check_metric_delta "genai time per output chunk +0.0075s"
    Otel_genai.Metric_name.client_operation_time_per_output_chunk
    ~labels
    ~before:before_chunk
    ~delta:0.0075

let test_attempt_and_run_outcomes () =
  let agent_name = "agent_core-attempt-1" in
  let labels = Otel_genai.agent_run_attrs ~agent_name in
  Alcotest.(check bool) "name is an agent label" true
    (List.assoc_opt Otel_genai.Attr_key.gen_ai_agent_name labels = Some (`String agent_name));
  Alcotest.(check bool) "one run may use several runtime ids" false
    (List.mem_assoc Otel_genai.Attr_key.masc_gen_ai_runtime_id labels);
  let events = ref [] and status = ref None and span = ref [] in
  let attempt () =
    (Bridge.make_sink ()).on_error
      ~provider:"first" ~model_id:"alias" ~message:"deadline exceeded"
      ~reason:Llm_provider.Metrics.Timeout
  in
  let run outcome =
    Otel_spans.with_test_event_emitter ~enabled:true
      ~emit_event:(fun ~name ~attrs -> events := (name, attrs) :: !events)
      ~emit_attrs:(fun ~attrs -> span := attrs @ !span)
      ~set_status:(fun s -> status := Some s)
      (fun () ->
         Otel_genai.with_agent_run_span ~agent_name
           ~error_type:(function `Input_required -> None | `Exhausted -> Some "provider")
           (fun () -> attempt (); outcome))
  in
  let recovered = run (Ok "recovered") in
  Alcotest.(check bool) "response preserved" true (recovered = Ok "recovered");
  Alcotest.(check bool) "recovery keeps the run clean" true (!status = None && !span = []);
  (match !events with
   | [name, attrs] ->
     Alcotest.(check string) "exception event name"
       Otel_genai.Event_name.client_operation_exception name;
     Alcotest.(check string) "failed provider" "first"
       (assoc_string Otel_genai.Attr_key.gen_ai_provider_name attrs);
     Alcotest.(check string) "exception type" "timeout" (assoc_string "exception.type" attrs);
     Alcotest.(check string) "exception detail" "deadline exceeded"
       (assoc_string "exception.message" attrs)
   | other -> Alcotest.failf "expected one exception, got %d" (List.length other));
  ignore (run (Error `Input_required));
  Alcotest.(check bool) "input required is not an error" true (!status = None);
  ignore (run (Error `Exhausted));
  Alcotest.(check string) "terminal category" "provider" (assoc_string "error.type" !span);
  match !status with
  | Some { Opentelemetry.Span_status.code; _ } ->
    Alcotest.(check bool) "terminal failure" true
      (code = Opentelemetry.Span_status.Status_code_error)
  | None -> Alcotest.fail "terminal failure did not mark the run"
;;

let test_streaming_callbacks_emit_otel_events () =
  let events = ref [] in
  let provider = "bridge-otel-provider" in
  let model_id = Printf.sprintf "bridge-otel-model-%d" (Unix.getpid ()) in
  Otel_spans.with_test_event_emitter ~enabled:true
    ~emit_event:(fun ~name ~attrs -> events := (name, attrs) :: !events)
    (fun () ->
       Bridge.emit_streaming_first_chunk ~provider ~model_id ~ttfrc_ms:25.0;
       Bridge.emit_streaming_chunk
         ~provider ~model_id ~chunk_index:3 ~inter_chunk_ms:7.5);
  match List.rev !events with
  | [ first_name, first_attrs; chunk_name, chunk_attrs ] ->
    Alcotest.(check string) "first chunk event" "ttfrc.received" first_name;
    Alcotest.(check string) "chunk event" "streaming.chunk" chunk_name;
    Alcotest.(check string)
      "first provider"
      provider
      (assoc_string "gen_ai.provider.name" first_attrs);
    Alcotest.(check string)
      "first model"
      model_id
      (assoc_string "gen_ai.request.model" first_attrs);
    Alcotest.(check bool)
      "first stream attr"
      true
      (assoc_bool Otel_genai.Attr_key.gen_ai_request_stream first_attrs);
    Alcotest.(check (float 0.0001))
      "first chunk in seconds" 0.025
      (assoc_float Otel_genai.Attr_key.gen_ai_response_time_to_first_chunk first_attrs);
    Alcotest.(check (float 0.0001))
      "ttfrc ms"
      25.0
      (assoc_float "masc.gen_ai.streaming.ttfrc_ms" first_attrs);
    Alcotest.(check int)
      "chunk index"
      3
      (assoc_int "masc.gen_ai.streaming.chunk_index" chunk_attrs);
    Alcotest.(check string)
      "chunk provider"
      provider
      (assoc_string "gen_ai.provider.name" chunk_attrs);
    Alcotest.(check string)
      "chunk model"
      model_id
      (assoc_string "gen_ai.request.model" chunk_attrs);
    Alcotest.(check bool)
      "chunk stream attr"
      true
      (assoc_bool Otel_genai.Attr_key.gen_ai_request_stream chunk_attrs);
    Alcotest.(check (float 0.0001))
      "inter chunk ms"
      7.5
      (assoc_float "masc.gen_ai.streaming.inter_chunk_ms" chunk_attrs)
  | other ->
    Alcotest.failf "expected two OTel streaming events, got %d"
      (List.length other)

let test_after_turn_measures_only_observed_latency () =
  let record = Masc.Keeper_hooks_agent_core_response_metrics.record_llm_inference_latency_metric in
  let labels = [ "model", Keeper_hooks_agent_core_types.runtime_lane_label ] in
  let read name = metric name ~labels in
  let duration = Metrics.metric_llm_inference_duration in
  let count = duration ^ "_count" in
  let sum_before = read duration and count_before = read count in
  let zero_before = read Metrics.metric_after_turn_telemetry_zero_latency in
  let missing_before = read Metrics.metric_after_turn_telemetry_missing in
  let calls_before = read Metrics.metric_after_turn_hook in
  let unavailable = Metrics.metric_after_turn_latency_unavailable in
  let unavailable_before =
    List.map (fun reason ->
      let labels = ("reason", reason) :: labels in
      labels, metric unavailable ~labels)
      [ "no_telemetry"; "missing"; "negative" ]
  in
  let observe request_latency_ms =
    let telemetry = { Agent_core.Types.default_inference_telemetry with request_latency_ms } in
    record ~telemetry:(Some telemetry)
  in
  record ~telemetry:None;
  observe None;
  observe (Some (-1));
  observe (Some 0);
  observe (Some 125);
  check_metric_delta "only the absent record counts as missing telemetry"
    Metrics.metric_after_turn_telemetry_missing ~labels ~before:missing_before ~delta:1.;
  check_metric_delta "all hook calls" Metrics.metric_after_turn_hook
    ~labels ~before:calls_before ~delta:5.;
  List.iter (fun (labels, before) ->
    check_metric_delta "unavailable duration" unavailable ~labels ~before ~delta:1.)
    unavailable_before;
  check_metric_delta "only measured durations" count ~labels ~before:count_before ~delta:2.;
  check_metric_delta "no artificial latency" duration ~labels ~before:sum_before ~delta:0.125;
  check_metric_delta "one measured zero" Metrics.metric_after_turn_telemetry_zero_latency
    ~labels ~before:zero_before ~delta:1.

let test_measured_zero_is_not_missing () =
  let model_id = Printf.sprintf "bridge-latency-zero-%d" (Unix.getpid ()) in
  let provider = "bridge-latency-provider" in
  let labels = [ "provider", provider; "model", model_id ] in
  let samples =
    [ Metrics.metric_llm_provider_request_latency, Otel_genai.Metric_name.client_operation_duration
    ; Metrics.metric_llm_provider_streaming_first_chunk, Otel_genai.Metric_name.client_operation_time_to_first_chunk
    ; Metrics.metric_llm_provider_streaming_inter_chunk, Otel_genai.Metric_name.client_operation_time_per_output_chunk ]
    |> List.concat_map (fun (local, genai) ->
      [ local, labels; genai, genai_base_labels ~provider ~model_id ])
    |> List.map (fun (name, labels) ->
      name, labels, metric name ~labels, metric (name ^ "_count") ~labels)
  in
  let sink = Bridge.make_sink () in
  sink.on_request_end ~provider ~model_id ~latency_ms:None;
  sink.on_request_end ~provider ~model_id ~latency_ms:(Some (-1));
  sink.on_request_end ~provider ~model_id ~latency_ms:(Some 0);
  sink.on_streaming_first_chunk ~provider ~model_id ~ttfrc_ms:0.;
  sink.on_streaming_chunk ~provider ~model_id ~chunk_index:1 ~inter_chunk_ms:0.;
  List.iter (fun (name, labels, sum, count) ->
    check_metric_delta (name ^ " keeps zero") name ~labels ~before:sum ~delta:0.;
    check_metric_delta (name ^ " one measured value")
      (name ^ "_count") ~labels ~before:count ~delta:1.) samples

let test_negative_request_latency_is_diagnosed () =
  let model_id =
    Printf.sprintf "bridge-latency-positive-%d" (Unix.getpid ())
  in
  let provider = "bridge-positive-provider" in
  let labels =
    [ ("provider", provider); ("model", model_id); ("reason", "negative_latency_ms") ]
  in
  let before =
    metric Metrics.metric_llm_provider_request_latency_clamped ~labels
  in
  Bridge.emit_request_latency ~provider ~model_id ~latency_ms:(-1) ();
  Bridge.emit_request_latency ~provider ~model_id ~latency_ms:0 ();
  Bridge.emit_request_latency ~provider ~model_id ~latency_ms:42 ();
  check_metric_delta "only the negative duration is rejected"
    Metrics.metric_llm_provider_request_latency_clamped
    ~labels ~before ~delta:1.0

let test_request_latency_without_provider_stays_unknown () =
  let model_id = Printf.sprintf "shared-latency-%d" (Unix.getpid ()) in
  let labels provider = [ "provider", provider; "model", model_id ] in
  let count = Metrics.metric_llm_provider_request_latency ^ "_count" in
  let samples provider = metric count ~labels:(labels provider) in
  let provider = "unrelated" in
  let known = samples provider and unknown = samples "unknown" in
  Bridge.emit_http_status ~provider ~model_id ~status:200;
  Bridge.emit_request_latency ~model_id ~latency_ms:125 ();
  check_metric_delta "status from another request is irrelevant"
    count ~labels:(labels provider) ~before:known ~delta:0.0;
  check_metric_delta "missing provider stays unknown"
    count ~labels:(labels "unknown") ~before:unknown ~delta:1.0;
  let sink = Bridge.make_sink () in
  let current = samples "current" in
  sink.on_request_end ~provider:"current" ~model_id ~latency_ms:(Some 33);
  check_metric_delta "explicit provider owns its latency"
    count ~labels:(labels "current") ~before:current ~delta:1.0

let test_error_reason_labels_use_typed_reason () =
  let model_id =
    Printf.sprintf "bridge-error-reason-%d" (Unix.getpid ())
  in
  let reason_labels reason =
    [ "provider", "unknown"; "model", model_id; "error_reason", reason ]
  in
  let before_timeout =
    metric Metrics.metric_llm_provider_errors_by_reason
      ~labels:(reason_labels "timeout")
  in
  let before_rate_limit =
    metric Metrics.metric_llm_provider_errors_by_reason
      ~labels:(reason_labels "rate_limit")
  in
  Bridge.emit_error
    ~model_id
    ~message:"deadline exceeded after 30s"
    ~reason:Llm_provider.Metrics.Timeout;
  Bridge.emit_error
    ~model_id
    ~message:"HTTP 429 rate limit exceeded"
    ~reason:Llm_provider.Metrics.Rate_limit;
  Bridge.emit_error
    ~model_id
    ~message:"request completed latency_ms=3429"
    ~reason:Llm_provider.Metrics.Unknown;
  check_metric_delta "timeout reason +1"
    Metrics.metric_llm_provider_errors_by_reason
    ~labels:(reason_labels "timeout") ~before:before_timeout ~delta:1.0;
  check_metric_delta "rate limit reason +1"
    Metrics.metric_llm_provider_errors_by_reason
    ~labels:(reason_labels "rate_limit") ~before:before_rate_limit ~delta:1.0

let () =
  Alcotest.run "llm_metric_bridge"
    [
      ( "metrics",
        [
          Alcotest.test_case "metric names are stable" `Quick
            test_metric_names_stable;
          Alcotest.test_case "metric store exports OTel samples" `Quick
            test_metric_store_exports_otel_samples;
          Alcotest.test_case "metric store registers OTel source once" `Quick
            test_metric_store_registers_otel_source_once;
          Alcotest.test_case "sink records AGENT_CORE callbacks" `Quick
            test_sink_records_agent_core_callbacks;
          Alcotest.test_case "streaming metrics ignore invalid ms" `Quick
            test_streaming_metrics_ignore_invalid_ms;
          Alcotest.test_case
            "streaming invalid ms increments typed counter" `Quick
            test_streaming_invalid_ms_increments_typed_counter;
          Alcotest.test_case
            "streaming invalid ms distinguishes not_finite from negative"
            `Quick
            test_streaming_invalid_ms_distinguishes_not_finite_from_negative;
          Alcotest.test_case "raw interval diagnostics" `Quick
            test_sink_reports_an_invalid_interval_and_measures_the_rest;
          Alcotest.test_case
            "request latency missing provider increments typed clamp reason" `Quick
            test_request_latency_missing_provider_counter;
          Alcotest.test_case
            "request latency no model_id increments typed clamp reason" `Quick
            test_request_latency_no_model_id_clamped_counter;
          Alcotest.test_case "request mode and reported response at the exporter" `Quick
            test_completion_usage_provenance;
          Alcotest.test_case "multiple operations in one span" `Quick test_multiple_operations_one_span;
          Alcotest.test_case "usage evidence" `Quick test_usage_evidence;
          Alcotest.test_case
            "token usage emits GenAI OTel surface" `Quick
            test_token_usage_emits_genai_otel_surface;
          Alcotest.test_case
            "usage details keep cache and reasoning out of token.type" `Quick
            test_usage_details_emit_cache_reasoning_attrs_without_token_type_aliases;
          Alcotest.test_case
            "usage details emit MASC finish reason extension" `Quick
            test_usage_details_emit_masc_finish_reason_extension;
          Alcotest.test_case
            "latency and streaming emit GenAI metrics" `Quick
            test_latency_and_streaming_emit_genai_metrics;
          Alcotest.test_case
            "attempt and run outcomes" `Quick
            test_attempt_and_run_outcomes;
          Alcotest.test_case "streaming callbacks emit OTel events" `Quick
            test_streaming_callbacks_emit_otel_events;
          Alcotest.test_case "after turn latency evidence" `Quick
            test_after_turn_measures_only_observed_latency;
          Alcotest.test_case "zero and unavailable durations" `Quick
            test_measured_zero_is_not_missing;
          Alcotest.test_case "negative request latency is diagnosed" `Quick
            test_negative_request_latency_is_diagnosed;
          Alcotest.test_case "request latency without provider stays unknown" `Quick
            test_request_latency_without_provider_stays_unknown;
          Alcotest.test_case "error reason labels use typed reason" `Quick
            test_error_reason_labels_use_typed_reason;
        ] );
    ]
