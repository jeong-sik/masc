open Masc_tui_core
open Wire_common
open Result.Syntax

let runtime_metrics_path = Runtime_metrics_graphql_query.get_path

type runtime_metrics_unavailable_cause =
  | Runtime_metrics_directory_unavailable
  | Runtime_metrics_files_unreadable of int
  | Runtime_metrics_rows_invalid of {
      malformed_rows : int;
      schema_violation_rows : int;
    }

type runtime_metrics_state =
  | Runtime_metrics_ready
  | Runtime_metrics_unavailable of runtime_metrics_unavailable_cause

type runtime_metrics_snapshot = {
  state : runtime_metrics_state;
  observed_at_unix : float option;
  window_minutes : int;
  attributed_entries : int;
  unattributed_entries : int;
  runtimes : Wire_model_metrics.model_metrics_row list;
  hourly_buckets : Wire_model_metrics.aggregated_metrics_bucket list;
  fleet_cache_hit_pct : float Observed.t;
  fleet_cost_usd : float Observed.t;
  fleet_input_tokens : int;
  fleet_output_tokens : int;
  fleet_cache_read_tokens : int;
  fleet_cache_creation_tokens : int;
  fleet_tool_calls : int;
}

let nonnegative_opt ~what = function
  | None -> Ok None
  | Some n ->
      let* n = nonnegative ~what n in
      Ok (Some n)

let decode_runtime_cached_input = function
  | None -> Ok None
  | Some (c : Runtime_metrics_graphql_t.cached_input) ->
      let* paired =
        Wire_model_metrics.paired_cached_input_of ~input_tokens:c.input_tokens
          ~cache_read_tokens:c.cache_read_tokens ~sample_count:c.sample_count
      in
      Ok (Some paired)

let decode_runtime_metrics_bucket
    (b : Runtime_metrics_graphql_t.runtime_metrics_bucket) :
    (Wire_model_metrics.model_metrics_bucket, string) result =
  let* entry_count = nonnegative ~what:"bucket entryCount" b.entry_count in
  let* () =
    Wire_model_metrics.validate_outcomes ~entry_count ~success_count:b.success_count
      ~error_count:b.error_count ~unobserved_outcome_count:b.unobserved_outcome_count
  in
  let* cached_input = decode_runtime_cached_input b.cached_input in
  let* input_tokens = nonnegative_opt ~what:"bucket inputTokens" b.input_tokens in
  let* output_tokens =
    nonnegative_opt ~what:"bucket outputTokens" b.output_tokens
  in
  let* cache_read_tokens =
    nonnegative_opt ~what:"bucket cacheReadTokens" b.cache_read_tokens
  in
  Ok
    {
      Wire_model_metrics.ts_start = b.ts_start;
      entry_count;
      success_count = b.success_count;
      error_count = b.error_count;
      unobserved_outcome_count = b.unobserved_outcome_count;
      p50_latency_ms = b.p50_latency_ms;
      p95_latency_ms = b.p95_latency_ms;
      error_rate = b.error_rate;
      total_cost_usd = b.total_cost_usd;
      cache_hit_ratio = b.cache_hit_ratio;
      cached_input;
      input_tokens;
      output_tokens;
      cache_read_tokens;
    }

let decode_runtime_metrics_runtime
    (r : Runtime_metrics_graphql_t.runtime_metrics_runtime) :
    (Wire_model_metrics.model_metrics_row, string) result =
  let model_id = String.trim r.runtime_id in
  if String.equal model_id "" then
    Error "runtimeMetrics.runtimes[].runtimeId must not be blank"
  else
    let* entry_count = nonnegative ~what:"runtime entryCount" r.entry_count in
    let* () =
      Wire_model_metrics.validate_outcomes ~entry_count ~success_count:r.success_count
        ~error_count:r.error_count ~unobserved_outcome_count:r.unobserved_outcome_count
    in
    let* total_input_tokens =
      nonnegative_opt ~what:"runtime totalInputTokens" r.total_input_tokens
    in
    let* total_output_tokens =
      nonnegative_opt ~what:"runtime totalOutputTokens" r.total_output_tokens
    in
    let* total_cache_read_tokens =
      nonnegative_opt ~what:"runtime totalCacheReadTokens"
        r.total_cache_read_tokens
    in
    let* total_cache_creation_tokens =
      nonnegative_opt ~what:"runtime totalCacheCreationTokens"
        r.total_cache_creation_tokens
    in
    let* cached_input = decode_runtime_cached_input r.cached_input in
    let* buckets =
      List.fold_left
        (fun acc b ->
          let* xs = acc in
          let* decoded = decode_runtime_metrics_bucket b in
          Ok (decoded :: xs))
        (Ok []) r.buckets
      |> Result.map List.rev
    in
    Ok
      {
        model_id;
        entry_count;
        Wire_model_metrics.success_count = r.success_count;
        Wire_model_metrics.error_count = r.error_count;
        unobserved_outcome_count = r.unobserved_outcome_count;
        Wire_model_metrics.avg_tok_per_sec = r.avg_tok_per_sec;
        Wire_model_metrics.p50_latency_ms = r.p50_latency_ms;
        Wire_model_metrics.p95_latency_ms = r.p95_latency_ms;
        total_input_tokens;
        total_output_tokens;
        total_cache_read_tokens;
        total_cache_creation_tokens;
        cached_input;
        Wire_model_metrics.total_cost_usd = r.total_cost_usd;
        Wire_model_metrics.total_tool_calls = r.total_tool_calls;
        buckets;
      }

(* Each unavailable cause answers its own counts; a count the cause does not
   carry, or one it lacks, is a decode error. *)
let decode_runtime_metrics_unavailable
    (u : Runtime_metrics_graphql_t.runtime_metrics_unavailable) =
  match (u.cause, u.unreadable_files, u.malformed_rows, u.schema_violation_rows)
  with
  | Runtime_metrics_graphql_t.DIRECTORY_UNAVAILABLE, None, None, None ->
      Ok Runtime_metrics_directory_unavailable
  | FILES_UNREADABLE, Some count, None, None ->
      Ok (Runtime_metrics_files_unreadable count)
  | ROWS_INVALID, None, Some malformed_rows, Some schema_violation_rows ->
      Ok (Runtime_metrics_rows_invalid { malformed_rows; schema_violation_rows })
  | DIRECTORY_UNAVAILABLE, _, _, _
  | FILES_UNREADABLE, _, _, _
  | ROWS_INVALID, _, _, _ ->
      Error "runtimeMetrics unavailable answer carries the wrong counts for its cause"

let decode_runtime_metrics ~observed_at json =
  let* normalized = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Runtime_metrics_graphql_t.query_root) =
    try
      Ok
        (Runtime_metrics_graphql_j.read_query_root
           (Yojson.Safe.init_lexer ())
           (Lexing.from_string (Yojson.Safe.to_string normalized)))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("runtime metrics GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("runtime metrics GraphQL JSON error: " ^ msg)
  in
  match root.Runtime_metrics_graphql_t.runtime_metrics with
  | Runtime_metrics_graphql_t.RuntimeMetricsUnavailable u ->
      let* cause = decode_runtime_metrics_unavailable u in
      Ok
        {
          state = Runtime_metrics_unavailable cause;
          observed_at_unix = None;
          window_minutes = 0;
          attributed_entries = 0;
          unattributed_entries = 0;
          runtimes = [];
          hourly_buckets = [];
          fleet_cache_hit_pct = Observed.unreported;
          fleet_cost_usd = Observed.unreported;
          fleet_input_tokens = 0;
          fleet_output_tokens = 0;
          fleet_cache_read_tokens = 0;
          fleet_cache_creation_tokens = 0;
          fleet_tool_calls = 0;
        }
  | RuntimeMetricsReady ready ->
      let* window_minutes =
        nonnegative ~what:"runtimeMetrics windowMinutes" ready.window_minutes
      in
      let* attributed_entries =
        nonnegative ~what:"runtimeMetrics attributedEntries"
          ready.attributed_entries
      in
      let* unattributed_entries =
        nonnegative ~what:"runtimeMetrics unattributedEntries"
          ready.unattributed_entries
      in
      let* runtimes =
        List.fold_left
          (fun acc r ->
            let* xs = acc in
            let* decoded = decode_runtime_metrics_runtime r in
            Ok (decoded :: xs))
          (Ok []) ready.runtimes
        |> Result.map List.rev
      in
      let hourly_buckets = Wire_model_metrics.aggregate_model_buckets runtimes in
      let ( fleet_cache_hit_pct
          , fleet_cost_usd
          , fleet_input_tokens
          , fleet_output_tokens
          , fleet_cache_read_tokens
          , fleet_cache_creation_tokens
          , fleet_tool_calls
          , _p95 ) =
        Wire_model_metrics.summarize_metrics_rows ~observed_at runtimes
      in
      Ok
        {
          state = Runtime_metrics_ready;
          observed_at_unix = Some ready.observed_at;
          window_minutes;
          attributed_entries;
          unattributed_entries;
          runtimes;
          hourly_buckets;
          fleet_cache_hit_pct;
          fleet_cost_usd;
          fleet_input_tokens;
          fleet_output_tokens;
          fleet_cache_read_tokens;
          fleet_cache_creation_tokens;
          fleet_tool_calls;
        }
