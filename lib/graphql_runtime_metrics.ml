module Schema = Gql_field_error.Schema
module Arg = Schema.Arg

(* ------------------------------------------------------------------------- *)
(* Runtime metrics history                                                    *)
(*                                                                           *)
(* The last day of every Keeper's decisions and of the cost ledger, per       *)
(* runtime that answered. A decision log that cannot be read is its own      *)
(* answer, never an empty history labelled ready.                            *)
(* ------------------------------------------------------------------------- *)

let runtime_metrics_cached_input_typ =
  Schema.obj "RuntimeMetricsCachedInput"
    ~fields:
      [ Schema.field "inputTokens"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (c : Model_inference_metrics.cached_input) ->
            c.ci_input_tokens)
      ; Schema.field "cacheReadTokens"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (c : Model_inference_metrics.cached_input) ->
            c.ci_cache_read_tokens)
      ; Schema.field "sampleCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (c : Model_inference_metrics.cached_input) ->
            c.ci_sample_count)
      ]

let runtime_metrics_bucket_typ =
  Schema.obj "RuntimeMetricsBucket"
    ~fields:
      [ Schema.field "tsStart"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (b : Model_inference_metrics.bucket_metric) ->
            b.b_ts_start)
      ; Schema.field "entryCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (b : Model_inference_metrics.bucket_metric) ->
            b.b_entry_count)
      ; Schema.field "successCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (b : Model_inference_metrics.bucket_metric) ->
            b.b_success_count)
      ; Schema.field "errorCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (b : Model_inference_metrics.bucket_metric) ->
            b.b_error_count)
      ; Schema.field "unobservedOutcomeCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (b : Model_inference_metrics.bucket_metric) ->
            b.b_unobserved_outcome_count)
      ; Schema.field "p50LatencyMs"
          ~typ:Schema.float
          ~args:Arg.[]
          ~resolve:(fun _ (b : Model_inference_metrics.bucket_metric) ->
            b.b_p50_latency_ms)
      ; Schema.field "p95LatencyMs"
          ~typ:Schema.float
          ~args:Arg.[]
          ~resolve:(fun _ (b : Model_inference_metrics.bucket_metric) ->
            b.b_p95_latency_ms)
      ; Schema.field "errorRate"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (b : Model_inference_metrics.bucket_metric) ->
            b.b_error_rate)
      ; Schema.field "totalCostUsd"
          ~typ:Schema.float
          ~args:Arg.[]
          ~resolve:(fun _ (b : Model_inference_metrics.bucket_metric) ->
            b.b_total_cost_usd)
      ; Schema.field "cacheHitRatio"
          ~typ:Schema.float
          ~args:Arg.[]
          ~resolve:(fun _ (b : Model_inference_metrics.bucket_metric) ->
            b.b_cache_hit_ratio)
      ; Schema.field "cachedInput"
          ~typ:runtime_metrics_cached_input_typ
          ~args:Arg.[]
          ~resolve:(fun _ (b : Model_inference_metrics.bucket_metric) ->
            b.b_cached_input)
      ; Schema.field "inputTokens"
          ~typ:Schema.int
          ~args:Arg.[]
          ~resolve:(fun _ (b : Model_inference_metrics.bucket_metric) ->
            b.b_input_tokens)
      ; Schema.field "outputTokens"
          ~typ:Schema.int
          ~args:Arg.[]
          ~resolve:(fun _ (b : Model_inference_metrics.bucket_metric) ->
            b.b_output_tokens)
      ; Schema.field "cacheReadTokens"
          ~typ:Schema.int
          ~args:Arg.[]
          ~resolve:(fun _ (b : Model_inference_metrics.bucket_metric) ->
            b.b_cache_read_tokens)
      ]

let runtime_metrics_runtime_typ =
  Schema.obj "RuntimeMetricsRuntime"
    ~fields:
      [ Schema.field "runtimeId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Model_inference_metrics.runtime_history_row) ->
            r.rh_stats.model_id)
      ; Schema.field "entryCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Model_inference_metrics.runtime_history_row) ->
            r.rh_stats.entry_count)
      ; Schema.field "successCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Model_inference_metrics.runtime_history_row) ->
            r.rh_stats.success_count)
      ; Schema.field "errorCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Model_inference_metrics.runtime_history_row) ->
            r.rh_stats.error_count)
      ; Schema.field "unobservedOutcomeCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Model_inference_metrics.runtime_history_row) ->
            r.rh_stats.unobserved_outcome_count)
      ; Schema.field "avgTokPerSec"
          ~typ:Schema.float
          ~args:Arg.[]
          ~resolve:(fun _ (r : Model_inference_metrics.runtime_history_row) ->
            r.rh_stats.avg_tok_per_sec)
      ; Schema.field "p50LatencyMs"
          ~typ:Schema.float
          ~args:Arg.[]
          ~resolve:(fun _ (r : Model_inference_metrics.runtime_history_row) ->
            r.rh_stats.p50_latency_ms)
      ; Schema.field "p95LatencyMs"
          ~typ:Schema.float
          ~args:Arg.[]
          ~resolve:(fun _ (r : Model_inference_metrics.runtime_history_row) ->
            r.rh_stats.p95_latency_ms)
      ; Schema.field "totalInputTokens"
          ~typ:Schema.int
          ~args:Arg.[]
          ~resolve:(fun _ (r : Model_inference_metrics.runtime_history_row) ->
            r.rh_stats.total_input_tokens)
      ; Schema.field "totalOutputTokens"
          ~typ:Schema.int
          ~args:Arg.[]
          ~resolve:(fun _ (r : Model_inference_metrics.runtime_history_row) ->
            r.rh_stats.total_output_tokens)
      ; Schema.field "totalCacheReadTokens"
          ~typ:Schema.int
          ~args:Arg.[]
          ~resolve:(fun _ (r : Model_inference_metrics.runtime_history_row) ->
            r.rh_stats.total_cache_read_tokens)
      ; Schema.field "totalCacheCreationTokens"
          ~typ:Schema.int
          ~args:Arg.[]
          ~resolve:(fun _ (r : Model_inference_metrics.runtime_history_row) ->
            r.rh_stats.total_cache_creation_tokens)
      ; Schema.field "cachedInput"
          ~typ:runtime_metrics_cached_input_typ
          ~args:Arg.[]
          ~resolve:(fun _ (r : Model_inference_metrics.runtime_history_row) ->
            r.rh_stats.cached_input)
      ; Schema.field "totalCostUsd"
          ~typ:Schema.float
          ~args:Arg.[]
          ~resolve:(fun _ (r : Model_inference_metrics.runtime_history_row) ->
            r.rh_stats.total_cost_usd)
      ; Schema.field "totalToolCalls"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Model_inference_metrics.runtime_history_row) ->
            r.rh_stats.total_tool_calls)
      ; Schema.field "buckets"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null runtime_metrics_bucket_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (r : Model_inference_metrics.runtime_history_row) ->
            r.rh_stats.buckets)
      ; Schema.field "readingCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Model_inference_metrics.runtime_history_row) ->
            r.rh_reading_count)
      ]

type runtime_metrics_ready = {
  rmr_observed_at : float;
  rmr_history : Model_inference_metrics.runtime_history_ready;
}

let runtime_metrics_ready_typ =
  Schema.obj "RuntimeMetricsReady"
    ~fields:
      [ Schema.field "observedAt"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (r : runtime_metrics_ready) -> r.rmr_observed_at)
      ; Schema.field "windowMinutes"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (_ : runtime_metrics_ready) ->
            Runtime_metrics_history.window_minutes)
      ; Schema.field "attributedEntries"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (r : runtime_metrics_ready) ->
            r.rmr_history.rh_attributed_entries)
      ; Schema.field "unattributedEntries"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (r : runtime_metrics_ready) ->
            r.rmr_history.rh_unattributed_entries)
      ; Schema.field "runtimes"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null runtime_metrics_runtime_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (r : runtime_metrics_ready) ->
            r.rmr_history.rh_runtimes)
      ; Schema.field "bucketMinutes"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (_ : runtime_metrics_ready) ->
            Runtime_metrics_history.bucket_minutes)
      ; Schema.field "attributedReadings"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (r : runtime_metrics_ready) ->
            r.rmr_history.rh_attributed_readings)
      ]

type runtime_metrics_unavailable_cause =
  | Rmuc_directory_unavailable
  | Rmuc_files_unreadable
  | Rmuc_rows_invalid
[@@deriving enumerate]

let runtime_metrics_unavailable_cause_name = function
  | Rmuc_directory_unavailable -> "DIRECTORY_UNAVAILABLE"
  | Rmuc_files_unreadable -> "FILES_UNREADABLE"
  | Rmuc_rows_invalid -> "ROWS_INVALID"

let runtime_metrics_unavailable_cause_typ =
  Schema.enum "RuntimeMetricsUnavailableCause"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value
             (runtime_metrics_unavailable_cause_name v)
             ~value:v)
         all_of_runtime_metrics_unavailable_cause)

(* [unreadableFiles] answers only [FILES_UNREADABLE]; the two row counts
   answer only [ROWS_INVALID]. *)
let runtime_metrics_unavailable_typ =
  Schema.obj "RuntimeMetricsUnavailable"
    ~fields:
      [ Schema.field "cause"
          ~typ:(Schema.non_null runtime_metrics_unavailable_cause_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (e : Model_inference_metrics.decision_read_error) ->
            match e with
            | Decision_directory_unavailable -> Rmuc_directory_unavailable
            | Decision_files_unreadable _ -> Rmuc_files_unreadable
            | Decision_rows_invalid _ -> Rmuc_rows_invalid)
      ; Schema.field "unreadableFiles"
          ~typ:Schema.int
          ~args:Arg.[]
          ~resolve:(fun _ (e : Model_inference_metrics.decision_read_error) ->
            match e with
            | Decision_files_unreadable count -> Some count
            | Decision_directory_unavailable | Decision_rows_invalid _ -> None)
      ; Schema.field "malformedRows"
          ~typ:Schema.int
          ~args:Arg.[]
          ~resolve:(fun _ (e : Model_inference_metrics.decision_read_error) ->
            match e with
            | Decision_rows_invalid { malformed_rows; _ } -> Some malformed_rows
            | Decision_directory_unavailable | Decision_files_unreadable _ ->
                None)
      ; Schema.field "schemaViolationRows"
          ~typ:Schema.int
          ~args:Arg.[]
          ~resolve:(fun _ (e : Model_inference_metrics.decision_read_error) ->
            match e with
            | Decision_rows_invalid { schema_violation_rows; _ } ->
                Some schema_violation_rows
            | Decision_directory_unavailable | Decision_files_unreadable _ ->
                None)
      ]

let runtime_metrics_observation_typ :
    (Graphql_request_context.ctx, [ `RuntimeMetricsObservation ]) Schema.abstract_typ =
  Schema.union "RuntimeMetricsObservation"

let runtime_metrics_as_ready =
  Schema.add_type runtime_metrics_observation_typ runtime_metrics_ready_typ

let runtime_metrics_as_unavailable =
  Schema.add_type runtime_metrics_observation_typ
    runtime_metrics_unavailable_typ

(* The per-model inference metrics as [Model_inference_metrics.aggregate] holds
   them. Only the fields a client reads are listed; the stream
   [GET /api/v1/models/metrics/stream] sends the whole aggregate. A model is
   named by its public runtime-lane label, as the stream names it: the concrete
   model identifier stays internal. The buckets and the cached-input pair are the types
   [Query.runtimeMetrics] already answers. *)
let models_metrics_model_typ =
  Schema.obj "ModelsMetricsModel"
    ~fields:
      [ Schema.field "modelId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Model_inference_metrics.model_stats) ->
            Model_inference_metrics.public_runtime_lane_label s.model_id)
      ; Schema.field "entryCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Model_inference_metrics.model_stats) ->
            s.entry_count)
      ; Schema.field "successCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Model_inference_metrics.model_stats) ->
            s.success_count)
      ; Schema.field "errorCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Model_inference_metrics.model_stats) ->
            s.error_count)
      ; Schema.field "unobservedOutcomeCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Model_inference_metrics.model_stats) ->
            s.unobserved_outcome_count)
      ; Schema.field "avgTokPerSec" ~typ:Schema.float ~args:Arg.[]
          ~resolve:(fun _ (s : Model_inference_metrics.model_stats) ->
            s.avg_tok_per_sec)
      ; Schema.field "p50LatencyMs" ~typ:Schema.float ~args:Arg.[]
          ~resolve:(fun _ (s : Model_inference_metrics.model_stats) ->
            s.p50_latency_ms)
      ; Schema.field "p95LatencyMs" ~typ:Schema.float ~args:Arg.[]
          ~resolve:(fun _ (s : Model_inference_metrics.model_stats) ->
            s.p95_latency_ms)
      ; Schema.field "totalInputTokens" ~typ:Schema.int ~args:Arg.[]
          ~resolve:(fun _ (s : Model_inference_metrics.model_stats) ->
            s.total_input_tokens)
      ; Schema.field "totalOutputTokens" ~typ:Schema.int ~args:Arg.[]
          ~resolve:(fun _ (s : Model_inference_metrics.model_stats) ->
            s.total_output_tokens)
      ; Schema.field "totalCacheReadTokens" ~typ:Schema.int ~args:Arg.[]
          ~resolve:(fun _ (s : Model_inference_metrics.model_stats) ->
            s.total_cache_read_tokens)
      ; Schema.field "totalCacheCreationTokens" ~typ:Schema.int ~args:Arg.[]
          ~resolve:(fun _ (s : Model_inference_metrics.model_stats) ->
            s.total_cache_creation_tokens)
      ; Schema.field "cachedInput"
          ~typ:runtime_metrics_cached_input_typ
          ~args:Arg.[]
          ~resolve:(fun _ (s : Model_inference_metrics.model_stats) ->
            s.cached_input)
      ; Schema.field "totalCostUsd" ~typ:Schema.float ~args:Arg.[]
          ~resolve:(fun _ (s : Model_inference_metrics.model_stats) ->
            s.total_cost_usd)
      ; Schema.field "totalToolCalls"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Model_inference_metrics.model_stats) ->
            s.total_tool_calls)
      ; Schema.field "buckets"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null runtime_metrics_bucket_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (s : Model_inference_metrics.model_stats) ->
            s.buckets)
      ]

let models_metrics_typ =
  Schema.obj "ModelsMetrics"
    ~fields:
      [ Schema.field "windowMinutes"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (a : Model_inference_metrics.aggregate) ->
            a.window_minutes)
      ; Schema.field "bucketMinutes"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (a : Model_inference_metrics.aggregate) ->
            a.bucket_minutes)
      ; Schema.field "totalEntries"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (a : Model_inference_metrics.aggregate) ->
            a.total_entries)
      ; Schema.field "totalErrorEntries"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (a : Model_inference_metrics.aggregate) ->
            a.total_error_entries)
      ; Schema.field "models"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null models_metrics_model_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (a : Model_inference_metrics.aggregate) -> a.models)
      ]
