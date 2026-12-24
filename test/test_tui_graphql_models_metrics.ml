(** TUI GraphQL [Query.modelsMetrics] contract test.

    Runs the query generated from
    [lib/masc_tui/protocol/models_metrics_graphql/models_metrics_graphql.atd]
    against the live [Masc.Graphql_api.handle_query] and decodes the server's
    answer through [Masc_tui_protocol.Wire_model_metrics.decode_models_metrics_query].
    A field the ATD selects that the schema does not have fails the live case.
    The same aggregate also goes through the REST serializer and the REST
    decoder, which the model-metrics stream still uses; both must give the same
    snapshot, so the chart draws the same values from either read. *)

module Graphql_api = Masc.Graphql_api
module Workspace = Masc.Workspace
module M = Model_inference_metrics
module Wire_model_metrics = Masc_tui_protocol.Wire_model_metrics
module Metrics_query = Masc_tui_protocol.Models_metrics_graphql_query
module Clock = Masc_tui_core.Clock
module Observed = Masc_tui_core.Observed

let t0 = Clock.Mono.of_ns 1_000_000_000L

let temp_dir () =
  let dir = Filename.temp_file "test_tui_graphql_models_metrics_" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o755;
  dir

let cleanup_dir dir =
  let rec rm path =
    if Sys.file_exists path then
      if Sys.is_directory path then (
        Array.iter (fun name -> rm (Filename.concat path name)) (Sys.readdir path);
        Unix.rmdir path)
      else Unix.unlink path
  in
  try rm dir with _ -> ()

let with_workspace f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_path)
    (fun () ->
      let config = Workspace_utils.default_config base_path in
      ignore (Workspace.init config ~agent_name:None);
      f ~config)

let raw_model = "openrouter:secret-model"

let zero_stats model_id : M.model_stats =
  { model_id
  ; entry_count = 0
  ; avg_tok_per_sec = None
  ; p50_tok_per_sec = None
  ; p95_tok_per_sec = None
  ; prompt_avg_tok_per_sec = None
  ; prompt_p50_tok_per_sec = None
  ; prompt_p95_tok_per_sec = None
  ; hw_decode_avg_tok_per_sec = None
  ; hw_decode_p50_tok_per_sec = None
  ; hw_decode_p95_tok_per_sec = None
  ; max_peak_memory_gb = None
  ; thinking_fraction = None
  ; avg_latency_ms = None
  ; p50_latency_ms = None
  ; p95_latency_ms = None
  ; total_input_tokens = None
  ; total_output_tokens = None
  ; total_cache_read_tokens = None
  ; cached_input = None
  ; total_cache_creation_tokens = None
  ; total_reasoning_tokens = None
  ; usage_sample_count = 0
  ; telemetry_sample_count = 0
  ; usage_missing_count = 0
  ; telemetry_missing_count = 0
  ; coverage_status = M.Coverage_full
  ; primary_coverage_stage = None
  ; primary_coverage_reason = None
  ; coverage_reason_counts = []
  ; success_count = 0
  ; error_count = 0
  ; total_cost_usd = None
  ; avg_tool_calls_per_turn = 0.0
  ; total_tool_calls = 0
  ; top_tools = []
  ; recent_entries = []
  ; buckets = []
  }

(* Every number differs from its neighbours, so a field read from the wrong
   column shows. *)
let busy : M.model_stats =
  { (zero_stats raw_model) with
    entry_count = 4
  ; success_count = 3
  ; error_count = 1
  ; avg_tok_per_sec = Some 42.5
  ; p50_latency_ms = Some 110.0
  ; p95_latency_ms = Some 330.0
  ; total_input_tokens = Some 1000
  ; total_output_tokens = Some 200
  ; total_cache_read_tokens = Some 500
  ; total_cache_creation_tokens = Some 50
  ; cached_input =
      Some { ci_input_tokens = 800; ci_cache_read_tokens = 500; ci_sample_count = 3 }
  ; total_cost_usd = Some 1.25
  ; total_tool_calls = 7
  ; buckets =
      [ { b_ts_start = 1_790_000_000.0
        ; b_entry_count = 4
        ; b_success_count = 3
        ; b_error_count = 1
        ; b_p50_latency_ms = Some 105.0
        ; b_p95_latency_ms = Some 320.0
        ; b_error_rate = 0.25
        ; b_total_cost_usd = Some 1.5
        ; b_cache_hit_ratio = Some 0.625
        ; b_cached_input =
            Some { ci_input_tokens = 400; ci_cache_read_tokens = 250; ci_sample_count = 2 }
        ; b_input_tokens = Some 900
        ; b_output_tokens = Some 190
        ; b_cache_read_tokens = Some 450
        }
      ]
  }

let idle : M.model_stats = zero_stats "local:idle"

let aggregate : M.aggregate =
  { window_minutes = 60
  ; bucket_minutes = 30
  ; models = [ busy; idle ]
  ; total_entries = 4
  ; total_error_entries = 1
  ; latency_buckets = []
  ; cost_read =
      Ok { malformed_rows = 0; schema_violation_rows = 0; identity_conflict_rows = 0 }
  }

(* Runs the generated query against the live server and returns the raw answer
   and what the reader was asked. *)
let ask ~window_minutes ~bucket_minutes =
  with_workspace @@ fun ~config ->
  let saw = ref [] in
  let reader ~window_minutes ~bucket_minutes =
    saw := (window_minutes, bucket_minutes) :: !saw;
    Ok aggregate
  in
  let resp =
    Graphql_api.handle_query ~config
      ~caller:(Masc_test_deps.operator_caller ())
      ~models_metrics:reader ~allow_mutations:false
      ~variables_json:
        (`Assoc
           [ ("windowMinutes", `Int window_minutes)
           ; ("bucketMinutes", `Int bucket_minutes)
           ])
      ~query:Metrics_query.compact_query ()
  in
  (match resp.status with
   | `OK -> ()
   | `Bad_request ->
       Alcotest.failf "expected HTTP 200 OK, got 400: %s" resp.body);
  (Yojson.Safe.from_string resp.body, List.rev !saw)

let ok_or_fail label = function
  | Ok v -> v
  | Error msg -> Alcotest.failf "%s: %s" label msg

let saw_t = Alcotest.(list (pair int int))

let test_query_fits_get_budget () =
  let path =
    Wire_model_metrics.models_metrics_path ~window_minutes:1440 ~bucket_minutes:60
  in
  Alcotest.(check bool) "models_metrics_path uses GET /graphql?query=" true
    (String.starts_with ~prefix:"/graphql?query=" path);
  Alcotest.(check bool) "models_metrics_path well under the 7500-char GET limit"
    true
    (String.length path < 7500);
  Alcotest.(check string) "operation_name" "TuiModelsMetricsQuery"
    Metrics_query.operation_name;
  Alcotest.(check string) "a window under one minute is read as one"
    (Wire_model_metrics.models_metrics_path ~window_minutes:1 ~bucket_minutes:0)
    (Wire_model_metrics.models_metrics_path ~window_minutes:0 ~bucket_minutes:0);
  Alcotest.(check string) "a negative bucket width is read as none"
    (Wire_model_metrics.models_metrics_path ~window_minutes:60 ~bucket_minutes:0)
    (Wire_model_metrics.models_metrics_path ~window_minutes:60 ~bucket_minutes:(-5));
  Alcotest.(check bool) "the width is part of the path" true
    (Wire_model_metrics.models_metrics_path ~window_minutes:60 ~bucket_minutes:30
     <> Wire_model_metrics.models_metrics_path ~window_minutes:60 ~bucket_minutes:0);
  Alcotest.(check string) "the stream keeps the REST route"
    "/api/v1/models/metrics/stream?window=1440&bucket_min=60"
    Wire_model_metrics.models_metrics_stream_path

let test_live_roundtrip_via_atdgen () =
  let json, saw = ask ~window_minutes:60 ~bucket_minutes:30 in
  Alcotest.check saw_t "the reader is asked for what the TUI wrote"
    [ (60, 30) ] saw;
  let snap =
    ok_or_fail "decode_models_metrics_query"
      (Wire_model_metrics.decode_models_metrics_query ~observed_at:t0 json)
  in
  Alcotest.(check (list int)) "the window, bucket and entry totals"
    [ 60; 30; 4; 1 ]
    [ snap.window_minutes; snap.bucket_minutes; snap.total_entries
    ; snap.total_error_entries ];
  (match snap.models with
   | [ row; quiet ] ->
       let expected_label =
         "runtime_lane_"
         ^ String.sub (Digest.to_hex (Digest.string raw_model)) 0 12
       in
       Alcotest.(check string) "a model is named by its public lane label"
         expected_label row.model_id;
       Alcotest.(check (list int)) "the row's counts" [ 4; 3; 1; 7 ]
         [ row.entry_count; row.success_count; row.error_count
         ; row.total_tool_calls ];
       Alcotest.(check (list (option (float 0.0))))
         "the rate, latencies and cost"
         [ Some 42.5; Some 110.0; Some 330.0; Some 1.25 ]
         [ row.avg_tok_per_sec; row.p50_latency_ms; row.p95_latency_ms
         ; row.total_cost_usd ];
       Alcotest.(check (list (option int))) "the token totals"
         [ Some 1000; Some 200; Some 500; Some 50 ]
         [ row.total_input_tokens; row.total_output_tokens
         ; row.total_cache_read_tokens; row.total_cache_creation_tokens ];
       (match row.cached_input with
        | Some ci ->
            Alcotest.(check (list int)) "the cached-input pair" [ 800; 500; 3 ]
              [ ci.input_tokens; ci.cache_read_tokens; ci.sample_count ]
        | None -> Alcotest.fail "expected a cached-input pair");
       (match row.buckets with
        | [ b ] ->
            Alcotest.(check (float 0.0)) "the bucket starts where it did"
              1_790_000_000.0 b.ts_start;
            Alcotest.(check (list int)) "the bucket's counts" [ 4; 3; 1 ]
              [ b.entry_count; b.success_count; b.error_count ];
            Alcotest.(check (list (option (float 0.0))))
              "the bucket's latencies, cost and hit ratio"
              [ Some 105.0; Some 320.0; Some 1.5; Some 0.625 ]
              [ b.p50_latency_ms; b.p95_latency_ms; b.total_cost_usd
              ; b.cache_hit_ratio ];
            Alcotest.(check (float 0.0)) "the error rate" 0.25 b.error_rate;
            Alcotest.(check (list (option int))) "the bucket's tokens"
              [ Some 900; Some 190; Some 450 ]
              [ b.input_tokens; b.output_tokens; b.cache_read_tokens ]
        | _ -> Alcotest.fail "expected one bucket");
       Alcotest.(check (list (option int)))
         "an idle model's sums stay unreported, not 0"
         [ None; None; None; None ]
         [ quiet.total_input_tokens; quiet.total_output_tokens
         ; quiet.total_cache_read_tokens; quiet.total_cache_creation_tokens ];
       Alcotest.(check (list (option (float 0.0))))
         "an idle model's rate, latencies and cost stay unreported"
         [ None; None; None; None ]
         [ quiet.avg_tok_per_sec; quiet.p50_latency_ms; quiet.p95_latency_ms
         ; quiet.total_cost_usd ];
       Alcotest.(check bool) "an idle model has no cached-input pair" true
         (Option.is_none quiet.cached_input && quiet.buckets = [])
   | rows -> Alcotest.failf "expected two models, got %d" (List.length rows));
  (* The REST body of the same aggregate is what the stream's frames carry. *)
  let rest =
    ok_or_fail "decode_models_metrics"
      (Wire_model_metrics.decode_models_metrics ~observed_at:t0 (M.to_json aggregate))
  in
  Alcotest.(check bool) "the REST body reads to the same models" true
    (snap.models = rest.models);
  Alcotest.(check bool) "and to the same hourly chart buckets" true
    (snap.hourly_buckets = rest.hourly_buckets);
  Alcotest.(check bool) "and to the same fleet totals" true
    (snap.fleet_input_tokens = rest.fleet_input_tokens
     && snap.fleet_output_tokens = rest.fleet_output_tokens
     && snap.fleet_cache_read_tokens = rest.fleet_cache_read_tokens
     && snap.fleet_cache_creation_tokens = rest.fleet_cache_creation_tokens
     && snap.fleet_tool_calls = rest.fleet_tool_calls
     && snap.fleet_p95_latency_ms = rest.fleet_p95_latency_ms
     && Observed.to_option snap.fleet_cost_usd
        = Observed.to_option rest.fleet_cost_usd
     && Observed.to_option snap.fleet_cache_hit_pct
        = Observed.to_option rest.fleet_cache_hit_pct);
  let _, saw = ask ~window_minutes:1440 ~bucket_minutes:0 in
  Alcotest.check saw_t "a width of none reaches the reader as 0"
    [ (1440, 0) ] saw

let model ?(model_id = {|"runtime_lane_aaaaaaaaaaaa"|}) ?(entry_count = "4")
    ?(p95 = "330.0") ?(input_tokens = "1000") ?(cached = "null")
    ?(buckets = "[]") () =
  Printf.sprintf
    {|{"modelId":%s,"entryCount":%s,"successCount":3,"errorCount":1,"avgTokPerSec":42.5,"p50LatencyMs":110.0,"p95LatencyMs":%s,"totalInputTokens":%s,"totalOutputTokens":200,"totalCacheReadTokens":500,"totalCacheCreationTokens":50,"cachedInput":%s,"totalCostUsd":1.25,"totalToolCalls":7,"buckets":%s}|}
    model_id entry_count p95 input_tokens cached buckets

let bucket ?(ts_start = "1790000000.0") ?(entry_count = "4") ?(cached = "null")
    ?(input_tokens = "900") () =
  Printf.sprintf
    {|{"tsStart":%s,"entryCount":%s,"successCount":3,"errorCount":1,"p50LatencyMs":105.0,"p95LatencyMs":320.0,"errorRate":0.25,"totalCostUsd":1.5,"cacheHitRatio":0.625,"cachedInput":%s,"inputTokens":%s,"outputTokens":190,"cacheReadTokens":450}|}
    ts_start entry_count cached input_tokens

let answer ?(window_minutes = "60") models =
  Yojson.Safe.from_string
    (Printf.sprintf
       {|{"data":{"modelsMetrics":{"windowMinutes":%s,"bucketMinutes":30,"totalEntries":4,"totalErrorEntries":1,"models":[%s]}}}|}
       window_minutes models)

let test_unreadable_answers_are_errors () =
  let is_error label json =
    match Wire_model_metrics.decode_models_metrics_query ~observed_at:t0 json with
    | Error _ -> ()
    | Ok _ -> Alcotest.failf "%s: expected an error" label
  in
  (match
     Wire_model_metrics.decode_models_metrics_query ~observed_at:t0
       (answer (model ~buckets:(Printf.sprintf "[%s]" (bucket ())) ()))
   with
   | Ok _ -> ()
   | Error msg -> Alcotest.failf "the baseline answer must decode: %s" msg);
  is_error "GraphQL errors"
    (Yojson.Safe.from_string
       {|{"errors":[{"message":"Models metrics reader is not configured"}],"data":null}|});
  is_error "no modelsMetrics" (Yojson.Safe.from_string {|{"data":{}}|});
  is_error "a blank model id" (answer (model ~model_id:{|"  "|} ()));
  is_error "a negative entry count" (answer (model ~entry_count:"-1" ()));
  is_error "a quoted entry count" (answer (model ~entry_count:{|"4"|} ()));
  is_error "a quoted p95" (answer (model ~p95:{|"330.0"|} ()));
  is_error "a quoted NaN p95" (answer (model ~p95:{|"NaN"|} ()));
  is_error "a negative token total" (answer (model ~input_tokens:"-1" ()));
  is_error "a quoted token total" (answer (model ~input_tokens:{|"1000"|} ()));
  is_error "a quoted window" (answer ~window_minutes:{|"60"|} (model ()));
  is_error "a negative window" (answer ~window_minutes:"-60" (model ()));
  is_error "cache reads above the input they came from"
    (answer
       (model
          ~cached:{|{"inputTokens":100,"cacheReadTokens":150,"sampleCount":1}|}
          ()));
  is_error "a cached-input pair with no samples"
    (answer
       (model
          ~cached:{|{"inputTokens":100,"cacheReadTokens":50,"sampleCount":0}|}
          ()));
  is_error "a quoted cached-input count"
    (answer
       (model
          ~cached:{|{"inputTokens":"100","cacheReadTokens":50,"sampleCount":1}|}
          ()));
  is_error "a quoted bucket start"
    (answer
       (model ~buckets:(Printf.sprintf "[%s]" (bucket ~ts_start:{|"1.0"|} ())) ()));
  is_error "a negative bucket entry count"
    (answer
       (model ~buckets:(Printf.sprintf "[%s]" (bucket ~entry_count:"-1" ())) ()));
  is_error "a quoted bucket token count"
    (answer
       (model
          ~buckets:(Printf.sprintf "[%s]" (bucket ~input_tokens:{|"900"|} ()))
          ()));
  is_error "a bucket cached-input pair that does not fit"
    (answer
       (model
          ~buckets:
            (Printf.sprintf "[%s]"
               (bucket
                  ~cached:
                    {|{"inputTokens":10,"cacheReadTokens":20,"sampleCount":1}|}
                  ()))
          ()));
  is_error "a model missing its success count"
    (answer
       {|{"modelId":"runtime_lane_aaaaaaaaaaaa","entryCount":4,"errorCount":1,"avgTokPerSec":null,"p50LatencyMs":null,"p95LatencyMs":null,"totalInputTokens":null,"totalOutputTokens":null,"totalCacheReadTokens":null,"totalCacheCreationTokens":null,"cachedInput":null,"totalCostUsd":null,"totalToolCalls":0,"buckets":[]}|})

let () =
  Alcotest.run "TUI GraphQL models metrics"
    [ ( "contract"
      , [ Alcotest.test_case "the query fits the GET budget" `Quick
            test_query_fits_get_budget
        ; Alcotest.test_case "the server's answer decodes through atdgen" `Quick
            test_live_roundtrip_via_atdgen
        ; Alcotest.test_case "an unreadable answer is an error" `Quick
            test_unreadable_answers_are_errors
        ] )
    ]
