(** Model metrics wire codecs: calls, tokens, cost and latency of each model over time. *)

open Masc_tui_core

val models_chart_window_minutes : int

val models_chart_bucket_minutes : int
(** The model spend chart reads 24 hours in 60-minute buckets. *)

val models_metrics_path : window_minutes:int -> bucket_minutes:int -> string
(** [GET /graphql] path of [Query.modelsMetrics]. The window reads as at least 1
    minute and the bucket width as at least 0 (no buckets). The stream path
    below keeps the REST route. *)

val models_metrics_stream_path : string
(** The live stream asks for the chart's window and bucket. Without them the
    server streams its 30-minute unbucketed aggregate, which cannot replace
    the chart's snapshot. *)

val compute_cache_hit_pct :
  input_tokens:int -> cache_read_tokens:int -> float option
(** Compute prompt cache hit percentage as [cache_read_tokens / input_tokens * 100],
    when the input is positive and reads are a valid subset of inclusive
    [input_tokens] per [Model_inference_metrics_entry]. *)

type paired_cached_input = {
  input_tokens : int;
  cache_read_tokens : int;
  sample_count : int;
}

type model_metrics_bucket = {
  ts_start : float;
  entry_count : int;
  success_count : int;
  error_count : int;
  unobserved_outcome_count : int;
  p50_latency_ms : float option;
  p95_latency_ms : float option;
  error_rate : float;
  total_cost_usd : float option;
  cache_hit_ratio : float option;
  cached_input : paired_cached_input option;
  input_tokens : int option;
  output_tokens : int option;
  cache_read_tokens : int option;
}

type model_metrics_row = {
  model_id : string;
  entry_count : int;
  success_count : int;
  error_count : int;
  unobserved_outcome_count : int;
  avg_tok_per_sec : float option;
  p50_latency_ms : float option;
  p95_latency_ms : float option;
  total_input_tokens : int option;
  total_output_tokens : int option;
  total_cache_read_tokens : int option;
  total_cache_creation_tokens : int option;
  cached_input : paired_cached_input option;
  total_cost_usd : float option;
  total_tool_calls : int;
  buckets : model_metrics_bucket list;
}

type aggregated_metrics_bucket = {
  ts_start : float;
  entry_count : int;
  success_count : int;
  error_count : int;
  total_cost_usd : float option;
  p95_latency_ms : float option;
  cache_hit_pct : float option;
  input_tokens : int option;
  output_tokens : int option;
  cache_read_tokens : int option;
}

type models_metrics_snapshot = {
  window_minutes : int;
  bucket_minutes : int;
  total_entries : int;
  total_error_entries : int;
  models : model_metrics_row list;
  hourly_buckets : aggregated_metrics_bucket list;
  fleet_cache_hit_pct : float Observed.t;
  fleet_cost_usd : float Observed.t;
  fleet_input_tokens : int;
  fleet_output_tokens : int;
  fleet_cache_read_tokens : int;
  fleet_cache_creation_tokens : int;
  fleet_tool_calls : int;
  fleet_p95_latency_ms : float option;
}

val decode_models_metrics :
  observed_at:Clock.Mono.t ->
  Yojson.Safe.t ->
  (models_metrics_snapshot, string) result
(** Decode the REST body, which the model-metrics stream's frames carry. *)

val decode_models_metrics_query :
  observed_at:Clock.Mono.t ->
  Yojson.Safe.t ->
  (models_metrics_snapshot, string) result
(** Decode the answer of {!models_metrics_path}. A count that is not a JSON
    integer, a latency that is not a finite JSON number, a negative count and a
    cached-input pair that does not fit its input tokens are errors, as in the
    REST body. *)

val validate_outcomes :
  entry_count:int -> success_count:int -> error_count:int ->
  unobserved_outcome_count:int -> (unit, string) result
(** A decision and a ledger-only reading cannot occupy the same entry.
    Rested entries contribute to none of these three counts. *)

val paired_cached_input_of :
  input_tokens:int -> cache_read_tokens:int -> sample_count:int ->
  (paired_cached_input, string) result

val aggregate_model_buckets : model_metrics_row list -> aggregated_metrics_bucket list

val summarize_metrics_rows :
  observed_at:Masc_tui_core.Clock.Mono.t -> model_metrics_row list ->
  Float.t Masc_tui_core.Observed.t * float Masc_tui_core.Observed.t * int * int * int * int * int * float option
