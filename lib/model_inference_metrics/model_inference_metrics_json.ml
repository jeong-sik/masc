(** Model_inference_metrics_json — JSON serialization, keeper prompt
    feedback rendering, and the composed cost-latency metrics payload
    for {!Model_inference_metrics}.

    Provider/model identities are projected to redacted public runtime
    lane labels at this boundary; raw model ids never appear in any
    emitted JSON or prompt text.

    Stage 04 of the godfile decomposition build plan
    (docs/audit/2026-05-18-godfile-decomposition-build-plan.html, Lane A).
    Internal sibling module of the facade; do not call directly from
    outside the library. *)

open Model_inference_metrics_entry
open Model_inference_metrics_reader
open Model_inference_metrics_aggregate

(* ── Public runtime-lane labels ─────────────────────────── *)

let public_runtime_label = "runtime"

let public_runtime_lane_label model_key =
  let digest = Digest.string model_key |> Digest.to_hex in
  "runtime_lane_" ^ String.sub digest 0 12

(* ── JSON serialization ─────────────────────────────────── *)

let cached_input_to_json = function
  | None -> `Null
  | Some paired -> `Assoc [
      "input_tokens", `Int paired.ci_input_tokens;
      "cache_read_tokens", `Int paired.ci_cache_read_tokens;
      "sample_count", `Int paired.ci_sample_count]

let bucket_metric_to_json (b : bucket_metric) : Yojson.Safe.t =
  `Assoc
    [ "ts_start", `Float b.b_ts_start
    ; "entry_count", `Int b.b_entry_count
    ; "success_count", `Int b.b_success_count
    ; "error_count", `Int b.b_error_count
    ; "p50_latency_ms", Json_util.float_opt_to_json b.b_p50_latency_ms
    ; "p95_latency_ms", Json_util.float_opt_to_json b.b_p95_latency_ms
    ; "error_rate", `Float b.b_error_rate
    ; "total_cost_usd", Json_util.float_opt_to_json b.b_total_cost_usd
    ; "cache_hit_ratio", Json_util.float_opt_to_json b.b_cache_hit_ratio
    ; "cached_input", cached_input_to_json b.b_cached_input
    ; "input_tokens", Json_util.int_opt_to_json b.b_input_tokens
    ; "output_tokens", Json_util.int_opt_to_json b.b_output_tokens
    ; "cache_read_tokens", Json_util.int_opt_to_json b.b_cache_read_tokens
    ]
;;

let cost_read_to_json = function
  | Ok diagnostics ->
    `Assoc
      [ "state", `String "available"
      ; "malformed_rows", `Int diagnostics.malformed_rows
      ; "schema_violation_rows", `Int diagnostics.schema_violation_rows
      ; "identity_conflict_rows", `Int diagnostics.identity_conflict_rows
      ]
  | Error error ->
    `Assoc
      [ "state", `String "unavailable"
      ; "detail", `String (Dated_jsonl.read_error_to_string error)
      ]
;;

let model_stats_to_json ?(model_label = public_runtime_label) (s : model_stats)
  : Yojson.Safe.t
  =
  `Assoc
    [ "model_id", `String model_label
    ; "entry_count", `Int s.entry_count
    ; "avg_tok_per_sec", Json_util.float_opt_to_json s.avg_tok_per_sec
    ; "p50_tok_per_sec", Json_util.float_opt_to_json s.p50_tok_per_sec
    ; "p95_tok_per_sec", Json_util.float_opt_to_json s.p95_tok_per_sec
    ; "prompt_avg_tok_per_sec", Json_util.float_opt_to_json s.prompt_avg_tok_per_sec
    ; "prompt_p50_tok_per_sec", Json_util.float_opt_to_json s.prompt_p50_tok_per_sec
    ; "prompt_p95_tok_per_sec", Json_util.float_opt_to_json s.prompt_p95_tok_per_sec
    ; "hw_decode_avg_tok_per_sec", Json_util.float_opt_to_json s.hw_decode_avg_tok_per_sec
    ; "hw_decode_p50_tok_per_sec", Json_util.float_opt_to_json s.hw_decode_p50_tok_per_sec
    ; "hw_decode_p95_tok_per_sec", Json_util.float_opt_to_json s.hw_decode_p95_tok_per_sec
    ; "max_peak_memory_gb", Json_util.float_opt_to_json s.max_peak_memory_gb
    ; "thinking_fraction", Json_util.float_opt_to_json s.thinking_fraction
    ; "avg_latency_ms", Json_util.float_opt_to_json s.avg_latency_ms
    ; "p50_latency_ms", Json_util.float_opt_to_json s.p50_latency_ms
    ; "p95_latency_ms", Json_util.float_opt_to_json s.p95_latency_ms
    ; "total_input_tokens", Json_util.int_opt_to_json s.total_input_tokens
    ; "total_output_tokens", Json_util.int_opt_to_json s.total_output_tokens
    ; "total_cache_read_tokens", Json_util.int_opt_to_json s.total_cache_read_tokens
    ; "cached_input", cached_input_to_json s.cached_input
    ; "total_cache_creation_tokens", Json_util.int_opt_to_json s.total_cache_creation_tokens
    ; "total_reasoning_tokens", Json_util.int_opt_to_json s.total_reasoning_tokens
    ; "usage_sample_count", `Int s.usage_sample_count
    ; "telemetry_sample_count", `Int s.telemetry_sample_count
    ; "usage_missing_count", `Int s.usage_missing_count
    ; "telemetry_missing_count", `Int s.telemetry_missing_count
    ; "coverage_status", `String (coverage_status_to_string s.coverage_status)
    ; "primary_coverage_stage", Json_util.string_opt_to_json s.primary_coverage_stage
    ; "primary_coverage_reason", Json_util.string_opt_to_json s.primary_coverage_reason
    ; ( "coverage_reason_counts"
      , `List
          (List.map
             (fun (c : coverage_reason_count) ->
                `Assoc [ "reason", `String c.crc_reason; "count", `Int c.crc_count ])
             s.coverage_reason_counts) )
    ; "success_count", `Int s.success_count
    ; "error_count", `Int s.error_count
    ; "total_cost_usd", Json_util.float_opt_to_json s.total_cost_usd
    ; "avg_tool_calls_per_turn", `Float s.avg_tool_calls_per_turn
    ; "total_tool_calls", `Int s.total_tool_calls
    ; ( "top_tools"
      , `List
          (List.map
             (fun (tool, count) -> `Assoc [ "tool", `String tool; "count", `Int count ])
             s.top_tools) )
    ; ( "recent_entries"
      , `List
          (List.map
             (fun (r : recent_entry) ->
                `Assoc
                  [ "ts_unix", `Float r.re_ts_unix
                  ; "outcome", `String r.re_outcome
                  ; "stop_reason", Json_util.string_opt_to_json r.re_stop_reason
                  ; "turn_lane", Json_util.string_opt_to_json r.re_turn_lane
                  ; "input_tokens", Json_util.int_opt_to_json r.re_input_tokens
                  ; "output_tokens", Json_util.int_opt_to_json r.re_output_tokens
                  ; ( "cache_read_tokens"
                    , Json_util.int_opt_to_json r.re_cache_read_tokens )
                  ; ( "cache_creation_tokens"
                    , Json_util.int_opt_to_json r.re_cache_creation_tokens )
                  ; "latency_ms", Json_util.float_opt_to_json r.re_latency_ms
                  ; "prompt_tok_per_sec", Json_util.float_opt_to_json r.re_prompt_tok_per_sec
                  ; "peak_memory_gb", Json_util.float_opt_to_json r.re_peak_memory_gb
                  ; "cost_usd", Json_util.float_opt_to_json r.re_cost_usd
                  ; "tools_count", `Int r.re_tools_count
                  ; ( "usage_reported"
                    , Json_util.bool_opt_to_json r.re_usage_reported )
                  ; ( "telemetry_reported"
                    , Json_util.bool_opt_to_json r.re_telemetry_reported )
                  ; "usage_trust", Json_util.string_opt_to_json r.re_usage_trust
                  ; ( "usage_anomaly_reasons"
                    , `List
                        (List.map
                           (fun reason -> `String reason)
                           r.re_usage_anomaly_reasons) )
                  ; "coverage_reason", Json_util.string_opt_to_json r.re_coverage_reason
                  ; "coverage_stage", Json_util.string_opt_to_json r.re_coverage_stage
                  ; "streaming_ttfrc_ms", Json_util.float_opt_to_json r.re_streaming_ttfrc_ms
                  ; "streaming_inter_chunk_count", Json_util.int_opt_to_json r.re_streaming_inter_chunk_count
                  ; "streaming_inter_chunk_avg_ms", Json_util.float_opt_to_json r.re_streaming_inter_chunk_avg_ms
                  ])
             s.recent_entries) )
    ; "buckets", `List (List.map bucket_metric_to_json s.buckets)
    ]
;;

let to_json (agg : aggregate) : Yojson.Safe.t =
  let latency_bucket_to_json b =
    `Assoc
      [ "lo", `Int b.lo_ms
      ; "hi", Json_util.int_opt_to_json b.hi_ms
      ; "n", `Int b.count
      ]
  in
  `Assoc
    [ "window_minutes", `Int agg.window_minutes
    ; "bucket_minutes", `Int agg.bucket_minutes
    ; "total_entries", `Int agg.total_entries
    ; "total_error_entries", `Int agg.total_error_entries
    ; "cost_ledger_read", cost_read_to_json agg.cost_read
    ; "latency_buckets", `List (List.map latency_bucket_to_json agg.latency_buckets)
    ; ( "models"
      , `List
          (List.map
             (fun stats ->
                model_stats_to_json
                  ~model_label:(public_runtime_lane_label stats.model_id)
                  stats)
             agg.models) )
    ]
;;

(* ── Keeper prompt feedback rendering ───────────────────── *)

let pct numerator denominator =
  if denominator <= 0 then 0.0
  else Float.of_int numerator *. 100.0 /. Float.of_int denominator
;;

let float_field ?(suffix = "") = function
  | None -> "unknown"
  | Some value -> Printf.sprintf "%.1f%s" value suffix
;;

let int_field = function
  | None -> "unknown"
  | Some value -> string_of_int value
;;

let prompt_lane_line (index : int) (stats : model_stats) =
  let lane = public_runtime_lane_label stats.model_id in
  let error_rate = pct stats.error_count stats.entry_count in
  Printf.sprintf
    "- lane %d %s: turns=%d success=%d errors=%d rested=%d error_rate=%.1f%% \
     p95_latency_ms=%s avg_tok_per_sec=%s input_tokens=%s output_tokens=%s \
     coverage=%s"
    index
    lane
    stats.entry_count
    stats.success_count
    stats.error_count
    (* A turn that neither succeeded nor failed rested. *)
    (stats.entry_count - stats.success_count - stats.error_count)
    error_rate
    (float_field stats.p95_latency_ms)
    (float_field stats.avg_tok_per_sec)
    (int_field stats.total_input_tokens)
    (int_field stats.total_output_tokens)
    (coverage_status_to_string stats.coverage_status)
;;

let render_keeper_prompt_feedback (agg : aggregate) =
  if agg.total_entries <= 0 then ""
  else
    let models =
      agg.models
      |> List.sort (fun a b -> Int.compare b.entry_count a.entry_count)
      |> take 3
    in
    let header =
      Printf.sprintf
        "Recent model telemetry (last %d minutes): total_turns=%d \
         error_turns=%d error_rate=%.1f%% observed_lanes=%d"
        agg.window_minutes
        agg.total_entries
        agg.total_error_entries
        (pct agg.total_error_entries agg.total_entries)
        (List.length agg.models)
    in
    let lane_lines = List.mapi (fun i stats -> prompt_lane_line (i + 1) stats) models in
    String.concat
      "\n"
      (header :: lane_lines
       @ [ "Use these redacted runtime-lane labels only as telemetry context; \
            do not invent concrete provider/model names from them." ])
;;

(* ── Provider stats JSON ────────────────────────────────── *)

(* ── Cost & Latency aggregator ─────────────────────────────
   Composes the O4 cost-latency metrics payload.  All raw entries
   are read once; per-agent stats, the provider-by-model cost
   matrix, the latency histogram, and the global p50/p95 are
   derived from that single pass. *)

let compute_cost_latency_json ~base_path ~window_minutes =
  let open Result.Syntax in
  let since_unix = Time_compat.now () -. (Float.of_int window_minutes *. 60.0) in
  let* entries, cost_read = read_complete_entries ~base_path ~since_unix in
  let samples_by_model = List.fold_left
    (fun samples (entry : raw_entry) ->
       match entry.outcome with
       | Keeper_decision_outcome.(Failed | Rested) -> samples
       | Keeper_decision_outcome.(Success | Checkpoint | Input_required) ->
         StringMap.update entry.model
           (fun previous -> Some (entry :: Option.value ~default:[] previous)) samples)
    StringMap.empty entries in
  let model_stats_list = aggregate_by_model entries |> List.map (fun stats ->
    let samples = match StringMap.find_opt stats.model_id samples_by_model with
      | Some samples -> samples | None -> [] in
    { stats with
      total_input_tokens = complete_sum ( + ) (fun (e : raw_entry) -> e.input_tokens) samples;
      total_output_tokens = complete_sum ( + ) (fun (e : raw_entry) -> e.output_tokens) samples;
      total_cost_usd = complete_sum ( +. ) (fun (e : raw_entry) -> e.cost_usd) samples }) in
  (* Keep explicit zero and unreported lanes; sort reported costs first. *)
  let per_agent =
    model_stats_list
    |> List.sort (fun a b ->
      Option.compare Float.compare b.total_cost_usd a.total_cost_usd)
    |> List.map (fun (m : model_stats) ->
      `Assoc
        [ "agent", `String (public_runtime_lane_label m.model_id)
        ; "in_tok", Json_util.int_opt_to_json m.total_input_tokens
        ; "out_tok", Json_util.int_opt_to_json m.total_output_tokens
        ; "cost", Json_util.float_opt_to_json m.total_cost_usd
        ; "p50_ms", Json_util.float_opt_to_json m.p50_latency_ms
        ; "p95_ms", Json_util.float_opt_to_json m.p95_latency_ms
        ])
  in
  (* Public matrix keeps cost shape without exporting provider/model identities. *)
  let providers = if model_stats_list = [] then [] else [ public_runtime_label ] in
  let model_ids =
    List.map (fun (stats : model_stats) -> public_runtime_lane_label stats.model_id) model_stats_list
  in
  let grid =
    match providers with
    | [] -> []
    | _ ->
      [ `List
          (List.map
             (fun (m : model_stats) ->
                Json_util.float_opt_to_json m.total_cost_usd)
             model_stats_list)
      ]
  in
  (* global p50/p95 from all entry latencies *)
  let all_latencies =
    entries |> List.filter_map (fun (e : raw_entry) -> e.latency_ms) |> Array.of_list
  in
  Array.sort Float.compare all_latencies;
  let global_p50 =
    if Array.length all_latencies = 0 then None else Some (percentile all_latencies 50.0)
  in
  let global_p95 =
    if Array.length all_latencies = 0 then None else Some (percentile all_latencies 95.0)
  in
  (* total cost across all models *)
  let total_cost_usd =
    complete_sum ( +. ) (fun (m : model_stats) -> m.total_cost_usd) model_stats_list
  in
  let latency_buckets = latency_histogram entries in
  let latency_bucket_to_json (b : latency_bucket) =
    `Assoc
      [ "lo", `Int b.lo_ms
      ; "hi", Json_util.int_opt_to_json b.hi_ms
      ; "n", `Int b.count
      ]
  in
  Ok (`Assoc
    [ "perAgent", `List per_agent
    ; ( "matrix"
      , `Assoc
          [ "providers", `List (List.map (fun p -> `String p) providers)
          ; "models", `List (List.map (fun m -> `String m) model_ids)
          ; "grid", `List grid
          ] )
    ; "latencyBuckets", `List (List.map latency_bucket_to_json latency_buckets)
    ; "p50", Json_util.float_opt_to_json global_p50
    ; "p95", Json_util.float_opt_to_json global_p95
    ; "total_cost_usd", Json_util.float_opt_to_json total_cost_usd
    ; "window_minutes", `Int window_minutes
    ; "cost_ledger_read", cost_read_to_json cost_read
    ; "generated_at", `Float (Time_compat.now ())
    ])
;;

type runtime_history_row =
  { rh_stats : model_stats
  ; rh_reading_count : int
  }

type runtime_history_ready =
  { rh_attributed_entries : int
  ; rh_attributed_readings : int
  ; rh_unattributed_entries : int
  ; rh_cost_read : cost_read_result
  ; rh_runtimes : runtime_history_row list
  }

type runtime_history =
  | Runtime_history_unavailable of decision_read_error
  | Runtime_history_ready of runtime_history_ready

let runtime_history ~bucket_minutes
    ({ entries; cost_read; decision_read } : Model_inference_metrics_kept.reading) =
  match decision_read with
  | Error error -> Runtime_history_unavailable error
  | Ok () ->
  let counted = runtime_counted entries in
  let turns, readings = List.partition (function
    | Turn (_ : raw_entry) | Turn_without_ledger_row (_ : raw_entry) -> true
    | Reading (_ : raw_entry) -> false) counted in
  let reading_count runtime_id = count_if (function
    | Reading (entry : raw_entry) -> String.equal entry.model runtime_id
    | Turn (_ : raw_entry) | Turn_without_ledger_row (_ : raw_entry) -> false) readings in
  let rh_runtimes = aggregate_counted_with_buckets ~bucket_minutes counted
  |> List.map (fun stats ->
    { rh_stats = stats; rh_reading_count = reading_count stats.model_id }) in
  Runtime_history_ready
    { rh_attributed_entries = List.length turns
    ; rh_attributed_readings = List.length readings
    ; rh_unattributed_entries = List.length entries - List.length counted
    ; rh_cost_read = cost_read
    ; rh_runtimes }

let runtime_metrics_json ~observed_at ~window_minutes ~bucket_minutes reading =
  let unavailable diagnostic =
    `Assoc [ "state", `String "unavailable";
      "observed_at", `Float observed_at; "window_minutes", `Int window_minutes;
      "decision_read", `Assoc diagnostic ] in
  match runtime_history ~bucket_minutes reading with
  | Runtime_history_unavailable Decision_directory_unavailable ->
      unavailable ["cause", `String "directory_unavailable"]
  | Runtime_history_unavailable (Decision_files_unreadable count) ->
      unavailable ["cause", `String "files_unreadable"; "unreadable_files", `Int count]
  | Runtime_history_unavailable
      (Decision_rows_invalid { malformed_rows; schema_violation_rows }) ->
      unavailable ["cause", `String "rows_invalid";
        "malformed_rows", `Int malformed_rows;
        "schema_violation_rows", `Int schema_violation_rows]
  | Runtime_history_ready ready ->
  let runtimes = List.map (fun row ->
    match model_stats_to_json ~model_label:row.rh_stats.model_id row.rh_stats with
    | `Assoc fields -> `Assoc (List.map (function
        | "model_id", value -> "runtime_id", value
        | field -> field) fields
        @ [ "reading_count", `Int row.rh_reading_count ])
    | json -> json) ready.rh_runtimes in
  `Assoc [ "state", `String "ready";
    "observed_at", `Float observed_at;
    "window_minutes", `Int window_minutes;
    "bucket_minutes", `Int bucket_minutes;
    "attributed_entries", `Int ready.rh_attributed_entries;
    "attributed_readings", `Int ready.rh_attributed_readings;
    "unattributed_entries", `Int ready.rh_unattributed_entries;
    "cost_read", cost_read_to_json ready.rh_cost_read;
    "runtimes", `List runtimes ]

let compute_runtime_metrics_json ~base_path ~window_minutes ~bucket_minutes =
  let observed_at = Time_compat.now () in
  let _kept, reading =
    Model_inference_metrics_kept.refresh ~base_path ~now:observed_at ~window_minutes
      Model_inference_metrics_kept.empty
  in
  runtime_metrics_json ~observed_at ~window_minutes ~bucket_minutes reading
