(** Aggregation functions for model inference metrics. *)

open Model_inference_metrics_entry

val aggregate_by_model : raw_entry list -> model_stats list
(** Every entry counts as a turn of its [model]. *)

val aggregate_counted : counted list -> model_stats list
(** One row per entry [model]. Turn, outcome, latency, tool, coverage and
    cost figures read the turns; usage and cache totals read the successful
    turns that have their own ledger row and every reading. *)

val aggregate_counted_with_buckets : bucket_minutes:int -> counted list -> model_stats list
(** {!aggregate_counted}, each row with its buckets of [bucket_minutes]: a
    bucket exists when a turn or a reading falls in it. A non-positive
    [bucket_minutes] leaves the buckets empty. *)

val runtime_counted : raw_entry list -> counted list
(** Each entry under the runtime that made it, as its [model]: a decision
    under the runtime that answered it, a reading no decision describes
    under the runtime its attempt ran on. A decision without its turn row
    is a {!Turn_without_ledger_row}. An entry that names neither runtime is
    left out. *)

val fleet_cost_usd : model_stats list -> float option
(** See {!Model_inference_metrics.fleet_cost_usd}. *)

val latency_histogram : raw_entry list -> latency_bucket list
val compute : base_path:string -> window_minutes:int -> (aggregate, read_error) result

val compute_with_buckets :
  base_path:string ->
  window_minutes:int ->
  bucket_minutes:int ->
  (aggregate, read_error) result

val aggregate_reading :
  window_minutes:int -> bucket_minutes:int ->
  Model_inference_metrics_kept.reading -> (aggregate, read_error) result
(** Aggregate one supplied immutable reading, without another store read or
    clock sample. Zero [bucket_minutes] omits buckets; otherwise only buckets
    containing an entry are emitted. Decision-read failures remain errors;
    cost-read diagnostics retain the existing aggregate contract. *)

val aggregate_buckets :
  base_path:string ->
  window_min:int ->
  bucket_min:int ->
  (model_bucketed list * cost_read_diagnostics, read_error) result
