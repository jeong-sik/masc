(** Dashboard timing populations and wire measurements. *)

module DOB = Dashboard_agent_core_bridge
module Json = Yojson.Safe.Util

let make_sample
      ?(provider = "anthropic")
      ?(model = "claude-opus")
      ?(ttfb = 100.0)
      ?(dur = 200.0)
      ?(serialization = 5.0)
      ?(usage_reported = true)
      ?(input = 100)
      ?(output = 200)
      ?(throughput = 1000.0)
      ?(cost = 0.001)
      ?(cache = false)
      ?(status = DOB.Success)
      ?(retry = 0)
      ()
  : DOB.sample
  =
  { provider_id = provider
  ; model_id = model
  ; ttfb_ms = Some ttfb
  ; total_duration_ms = Some dur
  ; run_duration_ms = None
  ; serialization_ms = Some serialization
  ; usage_reported
  ; input_tokens = (if usage_reported then Some input else None)
  ; output_tokens = (if usage_reported then Some output else None)
  ; throughput = (if usage_reported then Some (DOB.Native_decode throughput) else None)
  ; cost_usd = (if usage_reported then Some cost else None)
  ; cache_hit = (if usage_reported then Some cache else None)
  ; status
  ; retry_count = Some retry
  }
;;

let setup () = DOB.clear ()

let make_usage ?cost ?(cache_creation = 0) ?(cache_read = 0) ~input ~output ()
  : Agent_core.Types.api_usage
  =
  { input_tokens = input
  ; output_tokens = output
  ; cache_creation_input_tokens = cache_creation
  ; cache_read_input_tokens = cache_read
  ; cost_usd = cost
  }
;;

let make_telemetry ?timings ?request_latency_ms ?ttfrc_ms ?prefill_ms ()
  : Agent_core.Types.inference_telemetry
  =
  { system_fingerprint = None
  ; timings
  ; reasoning_tokens = None
  ; request_latency_ms
  ; peak_memory_gb = None
  ; provider_kind = None
  ; reasoning_effort = None
  ; canonical_model_id = None
  ; reported_model = None
  ; reported_token_usage = None
  ; invalid_cache_partition = false
  ; reported_cache_usage = None
  ; reasoning_source = None
  ; reasoning_prefix = None
  ; inline_content_replay = None
  ; response_replay = None
  ; effective_context_window = None
  ; cache_default_ttl = None
  ; cache_write_lifetime = None
  ; reported_gateway_spend = None
  ; cache_write_breakdown = None
  ; provider_internal_action_count = None
  ; ttfrc_ms
  ; prefill_ms
  ; upstream_provider = None
  ; pricing_issues = []
  ; total_token_mismatch = None
  ; tool_use_prompt_tokens = None
  }
;;

let make_response ?usage ?telemetry ?(model = "claude-opus") ()
  : Agent_core.Types.api_response
  =
  { id = "resp-1"
  ; model
  ; unreadable_tool_uses = []
  ; stop_reason = Agent_core.Types.EndTurn
  ; content = []
  ; usage
  ; telemetry
  }
;;

(* --- record + recent --- *)

let test_record_then_recent () =
  setup ();
  DOB.record (make_sample ());
  match DOB.recent () with
  | [ (sample, _) ] ->
    Alcotest.(check string) "provider preserved" "anthropic" sample.provider_id;
    Alcotest.(check string) "model preserved" "claude-opus" sample.model_id
  | xs -> Alcotest.failf "expected one sample, got %d" (List.length xs)
;;

let test_unknown_provider_filter_returns_empty () =
  setup ();
  DOB.record (make_sample ~provider:"anthropic" ());
  Alcotest.(check int)
    "unknown provider returns empty"
    0
    (List.length (DOB.recent ~provider:"nope" ()))
;;

(* --- per-provider isolation --- *)

let test_provider_filter_isolates_providers () =
  setup ();
  DOB.record (make_sample ~provider:"anthropic" ());
  DOB.record (make_sample ~provider:"anthropic" ());
  DOB.record (make_sample ~provider:"ollama" ());
  Alcotest.(check int)
    "anthropic isolated"
    2
    (List.length (DOB.recent ~provider:"anthropic" ()));
  Alcotest.(check int)
    "ollama isolated"
    1
    (List.length (DOB.recent ~provider:"ollama" ()));
  Alcotest.(check int) "all combined" 3 (List.length (DOB.recent ()))
;;

(* --- summary on empty / non-empty --- *)

let test_summary_empty () =
  setup ();
  let r = DOB.summary () in
  Alcotest.(check int) "sample_count" 0 r.DOB.sample_count;
  Alcotest.(check bool) "empty populations" true
    (r.first_chunk = None && r.request = None && r.run = None
     && r.cache_hit_ratio = None && r.total_cost_usd = None && r.error_ratio = None)
;;

let test_summary_percentile_nearest_rank () =
  setup ();
  (* Insert 10 samples with ttfb in {0, 100, 200, ..., 900}. *)
  for i = 0 to 9 do
    DOB.record (make_sample ~ttfb:(float_of_int (i * 100)) ())
  done;
  let r = DOB.summary () in
  Alcotest.(check int) "n=10" 10 r.DOB.sample_count;
  let dist = Option.get r.first_chunk in
  Alcotest.(check (float 1e-9)) "p50" 400.0 dist.p50_ms;
  Alcotest.(check (float 1e-9)) "p95" 900.0 dist.p95_ms;
  Alcotest.(check (float 1e-9)) "p99" 900.0 dist.p99_ms
;;

let test_sparse_populations () =
  setup ();
  let missing = { (make_sample ~usage_reported:false ()) with
    ttfb_ms = None; total_duration_ms = None; serialization_ms = None; retry_count = None } in
  DOB.record missing;
  DOB.record { missing with ttfb_ms = Some 0.; run_duration_ms = Some 80.; cache_hit = Some false };
  DOB.record { missing with total_duration_ms = Some 15.; cost_usd = Some 0. };
  let r = DOB.summary () in
  Alcotest.(check int) "three outcomes" 3 r.sample_count;
  let check name expected dist =
    let (d : DOB.distribution) = Option.get dist in
    Alcotest.(check int) (name ^ " coverage") 1 d.count;
    Alcotest.(check (float 0.)) name expected d.p50_ms
  in
  check "first chunk" 0. r.first_chunk;
  check "request" 15. r.request;
  check "run" 80. r.run;
  Alcotest.(check (pair int int)) "separate denominators" (1, 1) (r.cache_count, r.cost_count);
  Alcotest.(check (option (float 0.))) "measured zero" (Some 0.) r.total_cost_usd;
  Alcotest.(check (option (float 0.))) "observed miss" (Some 0.) r.cache_hit_ratio
;;

let test_summary_cache_and_cost () =
  setup ();
  DOB.record (make_sample ~cache:true ~cost:0.10 ());
  DOB.record (make_sample ~cache:false ~cost:0.20 ());
  DOB.record (make_sample ~cache:true ~cost:0.30 ());
  let r = DOB.summary () in
  Alcotest.(check (option (float 1e-9))) "cache_hit_ratio" (Some (2.0 /. 3.0)) r.DOB.cache_hit_ratio;
  Alcotest.(check (option (float 1e-9))) "total_cost_usd" (Some 0.60) r.DOB.total_cost_usd
;;

let test_summary_status_counts () =
  setup ();
  DOB.record (make_sample ~status:DOB.Success ());
  DOB.record (make_sample ~status:(DOB.Error { transient = true }) ());
  DOB.record (make_sample ~status:(DOB.Error { transient = false }) ());
  DOB.record (make_sample ~status:(DOB.Cancelled { reason = "user" }) ());
  let r = DOB.summary () in
  Alcotest.(check (option (float 1e-9))) "error_ratio" (Some 0.5) r.DOB.error_ratio;
  Alcotest.(check int) "cancelled_count" 1 r.DOB.cancelled_count
;;

(* --- dashboard JSON surface --- *)

let test_sample_json_preserves_signal_fields () =
  let json =
    DOB.sample_to_yojson
      (make_sample
         ~provider:"ollama"
         ~model:"qwen3"
         ~ttfb:12.0
         ~dur:34.0
         ~serialization:2.0
         ~input:123
         ~output:45
         ~throughput:200.0
         ~cost:0.03
         ~cache:true
         ~status:(DOB.Cancelled { reason = "operator" })
         ~retry:2
         ())
  in
  Alcotest.(check string)
    "provider preserved"
    "ollama"
    (json |> Json.member "provider_id" |> Json.to_string);
  Alcotest.(check string)
    "model preserved"
    "qwen3"
    (json |> Json.member "model_id" |> Json.to_string);
  Alcotest.(check (float 1e-9))
    "ttfb"
    12.0
    (json |> Json.member "ttfb_ms" |> Json.to_float);
  Alcotest.(check (float 1e-9))
    "duration"
    34.0
    (json |> Json.member "total_duration_ms" |> Json.to_float);
  Alcotest.(check (float 1e-9))
    "serialization"
    2.0
    (json |> Json.member "serialization_ms" |> Json.to_float);
  Alcotest.(check bool)
    "usage reported"
    true
    (json |> Json.member "usage_reported" |> Json.to_bool);
  Alcotest.(check int) "input" 123 (json |> Json.member "input_tokens" |> Json.to_int);
  Alcotest.(check int) "output" 45 (json |> Json.member "output_tokens" |> Json.to_int);
  Alcotest.(check (float 1e-9))
    "throughput"
    200.0
    (json |> Json.member "throughput_tokens_per_s" |> Json.to_float);
  Alcotest.(check (float 1e-9))
    "cost"
    0.03
    (json |> Json.member "cost_usd" |> Json.to_float);
  Alcotest.(check bool) "cache" true (json |> Json.member "cache_hit" |> Json.to_bool);
  Alcotest.(check string)
    "status kind"
    "cancelled"
    (json |> Json.member "status" |> Json.member "kind" |> Json.to_string);
  Alcotest.(check string)
    "status reason"
    "operator"
    (json |> Json.member "status" |> Json.member "reason" |> Json.to_string);
  Alcotest.(check int) "retry" 2 (json |> Json.member "retry_count" |> Json.to_int)
;;

(* --- clear --- *)

let test_clear_provider () =
  setup ();
  DOB.record (make_sample ~provider:"anthropic" ());
  DOB.record (make_sample ~provider:"ollama" ());
  DOB.clear ~provider:"anthropic" ();
  Alcotest.(check int)
    "cleared provider is empty"
    0
    (List.length (DOB.recent ~provider:"anthropic" ()));
  Alcotest.(check int) "other provider preserved" 1 (List.length (DOB.recent ~provider:"ollama" ()));
  Alcotest.(check int) "total reflects surviving provider" 1 (List.length (DOB.recent ()))
;;

(* --- AGENT_CORE response projection --- *)

let observed_sample ?usage ?cache_read ?cache_write ?timings input output =
  let telemetry : Agent_core.Types.inference_telemetry =
    { (make_telemetry ?timings ()) with
      reported_token_usage = Some
        { reported_input_tokens = input; reported_output_tokens = output }
    ; reported_cache_usage = Some
        { cache_creation_input_tokens = cache_write; cache_read_input_tokens = cache_read }
    }
  in
  DOB.sample_of_response ~provider_id:"provider" ~model_id:"model" ~status:DOB.Success
    (make_response ?usage ~telemetry ())
;;

let test_partial_usage () =
  let usage = make_usage ~input:0 ~output:0 () in
  let sample = observed_sample ~usage (Some 0) None in
  Alcotest.(check (option int)) "measured input zero" (Some 0) sample.input_tokens;
  Alcotest.(check (option int)) "omitted output" None sample.output_tokens;
  Alcotest.(check bool) "no derived rate" true (Option.is_none sample.throughput);
  Alcotest.(check bool) "JSON null" true
    (DOB.sample_to_yojson sample |> Json.member "output_tokens" = `Null);
  let invalid = observed_sample ~usage (Some (-1)) (Some 9) in
  Alcotest.(check (option int)) "invalid input" None invalid.input_tokens;
  Alcotest.(check (option int)) "other direction survives" (Some 9) invalid.output_tokens
;;

let test_wire_zero_without_compatibility_usage () =
  let sample = observed_sample (Some 0) (Some 0) in
  Alcotest.(check bool) "all-zero wire is reported" true sample.usage_reported;
  Alcotest.(check (option int)) "Ollama input" (Some 0) sample.input_tokens;
  Alcotest.(check (option int)) "Ollama output" (Some 0) sample.output_tokens
;;

let test_cache_observation () =
  let read ?cache_read () =
    let usage = make_usage ~input:0 ~output:0 () in
    (observed_sample ~usage ?cache_read None None).cache_hit
  in
  Alcotest.(check (option bool)) "no cache field" None (read ());
  Alcotest.(check (option bool)) "invalid cache count" None (read ~cache_read:(-1) ());
  Alcotest.(check (option bool)) "observed miss" (Some false) (read ~cache_read:0 ());
  Alcotest.(check (option bool)) "observed hit" (Some true) (read ~cache_read:1 ())
;;

let test_cache_precedence () =
  let timing cache_n : Agent_core.Types.inference_timings =
    { prompt_n = None; prompt_ms = None; prompt_per_second = None;
      predicted_n = None; predicted_ms = None; predicted_per_second = None;
      cache_n = Some cache_n }
  in
  let usage = make_usage ~input:10 ~output:5 () in
  let sample ?cache_read n =
    observed_sample ~usage ?cache_read ~timings:(timing n) (Some 10) (Some 5)
  in
  let check = Alcotest.(check (option bool)) in
  let with_counts input read write =
    observed_sample ~usage ~cache_read:read ~cache_write:write ~timings:(timing 5)
      (Some input) (Some 5)
  in
  check "wire read exceeds input, valid timing cannot repair it" None (sample ~cache_read:11 6).cache_hit;
  check "read and write overlap" None (with_counts 10 7 4).cache_hit;
  check "write alone exceeds input, no observed miss" None (with_counts 10 0 11).cache_hit;
  check "negative write cannot yield a hit" None (with_counts 10 1 (-1)).cache_hit;
  check "no overflow while checking the split" None (with_counts max_int max_int 1).cache_hit;
  check "exact full partition" (Some true) (with_counts 10 7 3).cache_hit;
  check "explicit zero at empty input" (Some false) (with_counts 0 0 0).cache_hit;
  check "positive read at empty input" None (with_counts 0 1 0).cache_hit;
  check "an invalid denominator is not a cache-only report" None (with_counts (-1) 1 0).cache_hit;
  setup ();
  List.iter DOB.record
    [ with_counts 10 7 4; with_counts 10 0 1; with_counts 10 7 3; sample ~cache_read:11 6 ];
  let summary = DOB.summary () in
  Alcotest.(check int) "all responses are retained" 4 summary.sample_count;
  Alcotest.(check int) "only consistent hits and misses are measured" 2 summary.cache_count;
  Alcotest.(check (option (float 0.))) "one hit among the two measurements"
    (Some 0.5) summary.cache_hit_ratio;
  check "wire miss outranks timing" (Some false) (sample ~cache_read:0 7).cache_hit;
  check "unreported cannot be recovered" None (sample 7).cache_hit;
  check "rejected timing cannot be recovered" None (sample 11).cache_hit;
  check "cache-only zero" (Some false) (observed_sample ~cache_read:0 None None).cache_hit;
  let legacy n =
    let telemetry = make_telemetry ~timings:(timing n) () in
    DOB.sample_of_response ~provider_id:"p" ~model_id:"m" ~status:DOB.Success
      (make_response ~usage ~telemetry ())
  in
  check "bounded native timing" (Some true) (legacy 10).cache_hit;
  check "out-of-range timing" None (legacy 11).cache_hit;
  let compatible ?timings cache_read =
    let usage = make_usage ~input:10 ~output:5 ~cache_read () in
    let telemetry = make_telemetry ?timings () in
    DOB.sample_of_response ~provider_id:"p" ~model_id:"m" ~status:DOB.Success
      (make_response ~usage ~telemetry ())
  in
  check "positive typed cache count" (Some true) (compatible 7).cache_hit;
  check "unmeasured compatibility zero" None (compatible 0).cache_hit;
  check "inconsistent typed cache count" None (compatible 11).cache_hit;
  check "timing precedes typed cache count" (Some false)
    (compatible ~timings:(timing 0) 7).cache_hit;
  check "an invalid timing is not repaired" None
    (compatible ~timings:(timing 11) 7).cache_hit;
  let usage = make_usage ~input:10 ~output:5 ~cache_read:7 () in
  check "capture omitted cache count" None (observed_sample ~usage (Some 10) (Some 5)).cache_hit
;;

let test_sample_of_response_uses_usage_and_native_telemetry () =
  let usage = make_usage ~input:11 ~output:5 ~cache_read:7 ~cost:0.12 () in
  let timings : Agent_core.Types.inference_timings =
    { prompt_n = Some 11
    ; prompt_ms = Some 510.0
    ; prompt_per_second = Some 21.55
    ; predicted_n = Some 5
    ; predicted_ms = Some 61.3
    ; predicted_per_second = Some 81.56
    ; cache_n = Some 7
    }
  in
  let telemetry = make_telemetry ~timings ~request_latency_ms:620 () in
  let response = make_response ~usage ~telemetry ~model:"gpt-4" () in
  let sample =
    DOB.sample_of_response
      ~provider_id:"openai_compat"
      ~model_id:"gpt-4"
      ~status:DOB.Success
      response
  in
  Alcotest.(check string) "provider preserved" "openai_compat" sample.provider_id;
  Alcotest.(check string) "model preserved" "gpt-4" sample.model_id;
  Alcotest.(check bool) "usage reported" true sample.usage_reported;
  Alcotest.(check bool) "input tokens" true (sample.input_tokens = Some 11);
  Alcotest.(check bool) "output tokens" true (sample.output_tokens = Some 5);
  Alcotest.(check (option (float 1e-9))) "prompt timing is independent" None sample.ttfb_ms;
  Alcotest.(check (option (float 1e-9))) "duration" (Some 620.0) sample.total_duration_ms;
  Alcotest.(check bool)
    "native throughput"
    true
    (sample.throughput = Some (DOB.Native_decode 81.56));
  Alcotest.(check bool) "cost" true (sample.cost_usd = Some 0.12);
  Alcotest.(check bool) "cache hit" true (sample.cache_hit = Some true)
;;

let test_sample_of_response_derives_wall_throughput () =
  let usage = make_usage ~input:100 ~output:50 () in
  let telemetry = make_telemetry ~request_latency_ms:250 () in
  let response = make_response ~usage ~telemetry ~model:"ollama:qwen" () in
  let sample =
    DOB.sample_of_response
      ~provider_id:"ollama"
      ~model_id:"ollama:qwen"
      ~status:DOB.Success
      response
  in
  Alcotest.(check (option (float 1e-9))) "duration" (Some 250.0) sample.total_duration_ms;
  Alcotest.(check bool)
    "wall throughput"
    true
    (sample.throughput = Some (DOB.Request_average 200.0))
;;

let test_sample_of_response_prefers_ttfrc_for_ttfb () =
  let usage = make_usage ~input:100 ~output:50 () in
  let timings : Agent_core.Types.inference_timings =
    { prompt_n = Some 100
    ; prompt_ms = Some 510.0
    ; prompt_per_second = Some 196.0
    ; predicted_n = Some 50
    ; predicted_ms = Some 100.0
    ; predicted_per_second = Some 500.0
    ; cache_n = None
    }
  in
  let telemetry =
    make_telemetry ~timings ~request_latency_ms:750 ~ttfrc_ms:42.0 ()
  in
  let response = make_response ~usage ~telemetry ~model:"kimi-for-coding" () in
  let sample =
    DOB.sample_of_response
      ~provider_id:"kimi_cli"
      ~model_id:"kimi-for-coding"
      ~status:DOB.Success
      response
  in
  Alcotest.(check (option (float 0.))) "first response chunk" (Some 42.) sample.ttfb_ms;
  Alcotest.(check (option (float 0.))) "request" (Some 750.) sample.total_duration_ms
;;

let test_distinct_clocks () =
  let usage = make_usage ~input:100 ~output:8 () in
  let read ?timings ?request_latency_ms ?ttfrc_ms ?prefill_ms ?run_duration_ms () =
    let telemetry = make_telemetry ?timings ?request_latency_ms ?ttfrc_ms ?prefill_ms () in
    DOB.sample_of_response ~provider_id:"p" ~model_id:"m" ?run_duration_ms
      ~status:DOB.Success (make_response ~usage ~telemetry ())
  in
  let missing = read ~prefill_ms:750. () in
  Alcotest.(check bool) "prompt time cannot supply a latency" true
    (missing.total_duration_ms = None && missing.ttfb_ms = None && missing.throughput = None);
  let zero = read ~ttfrc_ms:0. ~request_latency_ms:0 () in
  Alcotest.(check bool) "zero cannot be used as the rate denominator" true
    (zero.ttfb_ms = Some 0. && zero.total_duration_ms = Some 0. && zero.throughput = None);
  let run = read ~request_latency_ms:100 ~ttfrc_ms:100. ~run_duration_ms:2000. () in
  Alcotest.(check bool) "one call within a run" true
    (run.throughput = Some (DOB.Request_average 80.) && run.total_duration_ms = Some 100.
     && run.run_duration_ms = Some 2000.);
  let invalid = read ~request_latency_ms:(-1) ~ttfrc_ms:nan ~run_duration_ms:infinity () in
  Alcotest.(check bool) "invalid inputs excluded" true
    (invalid.ttfb_ms = None && invalid.total_duration_ms = None && invalid.run_duration_ms = None);
  let timings : Agent_core.Types.inference_timings =
    { prompt_n = None; prompt_ms = Some 120.; prompt_per_second = None
    ; predicted_n = Some 6; predicted_ms = Some 0.5; predicted_per_second = None; cache_n = None }
  in
  let decoded = read ~timings () in
  Alcotest.(check bool) "the native count and submillisecond interval stay paired" true
    (decoded.throughput = Some (DOB.Timed_decode 12000.) && decoded.total_duration_ms = None);
  let orphan = read ~timings:{ timings with predicted_n = None } () in
  Alcotest.(check bool) "a decode interval needs its own token count" true
    (orphan.throughput = None)
;;

let observed_throughput response =
  let s = DOB.sample_of_response ~provider_id:"lane" ~model_id:"label" ~status:DOB.Success response in
  s.throughput
;;

let ollama_rate fields =
  let body =
    {|{"model":"m","message":{"role":"assistant","content":"ok"},"done":true,"done_reason":"stop",|}
    ^ fields ^ "}" in
  match Llm_provider.Backend_ollama.parse_ollama_response_with_json body with
  | Error error -> Alcotest.fail (Llm_provider.Backend_ollama.response_error_message error)
  | Ok (_, response) -> observed_throughput response
;;

let test_ollama_rate_source () =
  Alcotest.(check bool) "count over duration" true
    (ollama_rate {|"eval_count":6,"eval_duration":1000000000|} = Some (DOB.Timed_decode 6.));
  Alcotest.(check bool) "measured zero" true
    (ollama_rate {|"eval_count":0,"eval_duration":1000000000|} = Some (DOB.Timed_decode 0.))
;;

let test_invalid_ollama_rate () =
  List.iter (fun fields ->
    Alcotest.(check bool) fields true (Option.is_none (ollama_rate fields)))
    [ {|"eval_count":-1,"eval_duration":1000000000|}
    ; {|"eval_count":4,"eval_count":3,"eval_duration":1000000000|}
    ; {|"eval_count":4.5,"eval_duration":1000000000|}
    ; {|"eval_count":4,"eval_duration":0|}
    ; {|"eval_count":4,"eval_duration":1000,"eval_duration":2000|} ]
;;

let test_invalid_chat_cache_partition () =
  let check label usage expected =
    let body =
      {|{"id":"c","model":"m","choices":[{"message":{"content":"ok"},"finish_reason":"stop"}],"usage":|}
      ^ usage ^ "}" in
    let response =
      match Llm_provider.Backend_openai_parse.parse_openai_response_result body with
      | Ok response -> response
      | Error _ -> Alcotest.fail "expected a parsed OpenAI response"
    in
    let sample = DOB.sample_of_response ~provider_id:"p" ~model_id:"m" ~status:DOB.Success response in
    Alcotest.(check (option bool)) label expected sample.cache_hit
  in
  check "invalid input" {|{"prompt_tokens":-1,"completion_tokens":2,"prompt_tokens_details":{"cached_tokens":1}}|} None;
  check "invalid write" {|{"prompt_tokens":10,"completion_tokens":2,"prompt_tokens_details":{"cached_tokens":1,"cache_write_tokens":-1}}|} None;
  check "omitted write" {|{"prompt_tokens":10,"completion_tokens":2,"prompt_tokens_details":{"cached_tokens":1}}|} (Some true);
  check "zero read and write" {|{"prompt_tokens":10,"completion_tokens":2,"prompt_tokens_details":{"cached_tokens":0,"cache_write_tokens":0}}|} (Some false)
;;

let test_chat_timing_evidence () =
  let open Llm_provider in
  let check fields expected =
    let packet message =
      {|{"id":"c","model":"m","choices":[{"index":0,"finish_reason":"stop","|}
      ^ message ^ {|":{"content":"ok"}}],|} ^ fields ^ "}" in
    let sync = Backend_openai_parse.parse_openai_response_result (packet "message")
        |> Result.get_ok in
    let streamed = Openai_wire.parse_openai_sse_chunk
        ~streaming_reasoning:Reasoning_dialect.No_streaming_reasoning (packet "delta") in
    let chunk = match streamed with
      | Openai_wire.Openai_chunk chunk -> chunk
      | _ -> Alcotest.fail "expected a timing chunk" in
    let timing = Option.bind sync.telemetry (fun t -> t.timings) in
    Alcotest.(check bool) ("sync rate " ^ fields) true (observed_throughput sync = expected);
    Alcotest.(check bool) "same timing evidence on both paths" true (timing = chunk.chunk_timings)
  in
  check {|"usage":{"completion_tokens":6,"output_tokens":9},"timings":{"predicted_ms":0.5}|} None;
  check {|"usage":{"completion_tokens":6},"timings":{"predicted_ms":0.5}|} None;
  check {|"timings":{"predicted_n":2,"predicted_n":7,"predicted_ms":0.5}|} None;
  check {|"timings":{"predicted_n":6,"predicted_ms":0.5}|} (Some (DOB.Timed_decode 12000.));
  check {|"usage":{"output_tokens":6,"generation_tps":5}|} (Some (DOB.Native_decode 5.));
  check {|"timings":{"predicted_per_second":5}|} (Some (DOB.Native_decode 5.))
;;

let test_record_response_records_missing_usage_as_unknown_sample () =
  setup ();
  let response =
    make_response
      ~telemetry:(make_telemetry ~request_latency_ms:33 ())
      ~model:"kimi-for-coding"
      ()
  in
  DOB.record_response
    ~provider_id:"kimi_cli"
    ~model_id:"kimi-for-coding"
    ~status:(DOB.Error { transient = false })
    response;
  match DOB.recent ~provider:"kimi_cli" () with
  | [ (sample, _) ] ->
    Alcotest.(check string) "provider preserved" "kimi_cli" sample.provider_id;
    Alcotest.(check string) "model preserved" "kimi-for-coding" sample.model_id;
    Alcotest.(check bool) "usage reported" false sample.usage_reported;
    Alcotest.(check bool) "input tokens unknown" true (sample.input_tokens = None);
    Alcotest.(check bool) "output tokens unknown" true (sample.output_tokens = None);
    Alcotest.(check bool) "throughput unknown" true (sample.throughput = None);
    Alcotest.(check bool) "cost unknown" true (sample.cost_usd = None);
    Alcotest.(check (option (float 1e-9))) "duration" (Some 33.0) sample.total_duration_ms;
    Alcotest.(check bool) "cache hit unknown" true (sample.cache_hit = None)
  | xs -> Alcotest.failf "expected one sample, got %d" (List.length xs)
;;

let test_sparse_sample_json () =
  let sample = DOB.sample_of_response ~provider_id:"p" ~model_id:"m"
      ~run_duration_ms:17. ~status:DOB.Success (make_response ()) in
  let fields = Json.to_assoc (DOB.sample_to_yojson sample) in
  List.iter (fun key ->
    Alcotest.(check bool) (key ^ " explicitly unavailable") true
      (List.assoc_opt key fields = Some `Null))
    ["ttfb_ms"; "total_duration_ms"; "serialization_ms"; "retry_count";
     "throughput_tokens_per_s"; "throughput_basis"];
  Alcotest.(check bool) "run duration retained" true
    (List.assoc_opt "run_duration_ms" fields = Some (`Float 17.));
  let rate = DOB.sample_to_yojson (make_sample ()) in
  Alcotest.(check string) "measured basis" "native_decode" (Json.member "throughput_basis" rate |> Json.to_string)
;;

let test_serialization_ms_propagates_through_sample_of_response () =
  let usage = make_usage ~input:10 ~output:5 () in
  let response = make_response ~usage () in
  let sample =
    DOB.sample_of_response
      ~provider_id:"openai_compat"
      ~model_id:"gpt-4"
      ~serialization_ms:7.5
      ~status:DOB.Success
      response
  in
  Alcotest.(check (option (float 1e-9))) "serialization_ms preserved" (Some 7.5) sample.serialization_ms
;;

let test_record_response_serialization_ms_round_trips () =
  setup ();
  let response =
    make_response ~telemetry:(make_telemetry ~request_latency_ms:100 ()) ()
  in
  DOB.record_response
    ~provider_id:"anthropic"
    ~model_id:"claude"
    ~serialization_ms:3.14
    ~status:DOB.Success
    response;
  match DOB.recent ~provider:"anthropic" () with
  | [ (sample, _) ] ->
    Alcotest.(check (option (float 1e-9)))
      "serialization_ms round-trips"
      (Some 3.14)
      sample.serialization_ms
  | xs -> Alcotest.failf "expected one sample, got %d" (List.length xs)
;;

let () =
  Alcotest.run
    "Dashboard_agent_core_bridge"
    [ ( "record_recent"
      , [ Alcotest.test_case "record + recent" `Quick test_record_then_recent
        ; Alcotest.test_case
            "unknown provider filter"
            `Quick
            test_unknown_provider_filter_returns_empty
        ] )
    ; ( "provider_filter"
      , [ Alcotest.test_case
            "per-provider isolation"
            `Quick
            test_provider_filter_isolates_providers
        ] )
    ; ( "summary"
      , [ Alcotest.test_case "empty" `Quick test_summary_empty
        ; Alcotest.test_case
            "percentile nearest-rank"
            `Quick
            test_summary_percentile_nearest_rank
        ; Alcotest.test_case "cache hit + cost" `Quick test_summary_cache_and_cost
        ; Alcotest.test_case "status counts" `Quick test_summary_status_counts
        ] )
    ; ( "json"
      , [ Alcotest.test_case
            "sample fields"
            `Quick
            test_sample_json_preserves_signal_fields
        ] )
    ; ( "clear"
      , [ Alcotest.test_case "clear provider" `Quick test_clear_provider
        ] )
    ; ( "agent_core_response"
      , [ Alcotest.test_case "independent token directions" `Quick test_partial_usage
        ; Alcotest.test_case "wire zero without usage" `Quick test_wire_zero_without_compatibility_usage
        ; Alcotest.test_case "cache evidence" `Quick test_cache_observation
        ; Alcotest.test_case "cache precedence" `Quick test_cache_precedence
        ; Alcotest.test_case
            "usage + native telemetry"
            `Quick
            test_sample_of_response_uses_usage_and_native_telemetry
        ; Alcotest.test_case
            "wall throughput fallback"
            `Quick
            test_sample_of_response_derives_wall_throughput
        ; Alcotest.test_case
            "ttfrc drives ttfb"
            `Quick
            test_sample_of_response_prefers_ttfrc_for_ttfb
        ; Alcotest.test_case
            "independent run, request, and decode clocks" `Quick test_distinct_clocks
        ; Alcotest.test_case
            "each signal has its own population" `Quick test_sparse_populations
        ; Alcotest.test_case
            "missing usage records unknown sample"
            `Quick
            test_record_response_records_missing_usage_as_unknown_sample
        ] )
    ; ( "provider timing"
      , [ Alcotest.test_case "Ollama rate basis" `Quick test_ollama_rate_source
        ; Alcotest.test_case "invalid Ollama rate" `Quick test_invalid_ollama_rate
        ; Alcotest.test_case "OpenAI malformed cache counts remain unmeasured" `Quick test_invalid_chat_cache_partition
        ; Alcotest.test_case "OpenAI timed counts and rate evidence" `Quick test_chat_timing_evidence
        ] )
    ; ( "signal values"
      , [ Alcotest.test_case "missing signals and rate basis" `Quick test_sparse_sample_json
        ; Alcotest.test_case
            "serialization_ms via sample_of_response"
            `Quick
            test_serialization_ms_propagates_through_sample_of_response
        ; Alcotest.test_case
            "serialization_ms round-trips via record_response"
            `Quick
            test_record_response_serialization_ms_round_trips
        ] )
    ]
;;
